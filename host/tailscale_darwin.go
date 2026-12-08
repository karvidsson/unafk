package main

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// localAPI asks the Tailscale app on this Mac directly, the way its own
// command line tool does: over loopback, with the port and password the app
// leaves in a file only this user can read. The tool itself can hang at
// start, which used to keep the host from listening at all.
func localAPI(path string) ([]byte, error) {
	home, _ := os.UserHomeDir()
	files, _ := filepath.Glob(filepath.Join(home, "Library", "Group Containers", "*io.tailscale.ipn.macos", "sameuserproof-*"))
	more, _ := filepath.Glob("/Library/Tailscale/sameuserproof-*")
	client := http.Client{Timeout: 5 * time.Second}
	err := errors.New("the Tailscale app left no local address")
	for _, f := range append(files, more...) {
		parts := strings.SplitN(filepath.Base(f), "-", 3)
		if len(parts) != 3 {
			continue
		}
		req, _ := http.NewRequest("GET", fmt.Sprintf("http://127.0.0.1:%s/localapi/v0/%s", parts[1], path), nil)
		req.SetBasicAuth("", parts[2])
		var resp *http.Response
		if resp, err = client.Do(req); err != nil {
			continue
		}
		body, rerr := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
		resp.Body.Close()
		if rerr == nil && resp.StatusCode == http.StatusOK {
			return body, nil
		}
		err = fmt.Errorf("tailscale local api: %s", resp.Status)
	}
	return nil, err
}
