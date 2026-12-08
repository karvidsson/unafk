package main

// The host updates itself from the project's releases.
//
// Every release publishes host-update.json, a small list of the host builds in
// it, and host-update.json.sig, an Ed25519 signature of that file made with a
// key that never leaves the release machine. The host trusts a build only if
// the list is signed by that key, names a version newer than the running one,
// and the downloaded file has the size and SHA-256 the list gives. The
// download address must be one of the project's own release files.
//
// An update is installed when nobody is connected, and the host starts again
// by itself. "Update by itself" in the menu (or "updates": false in the
// settings file) turns the installing off; the host then only says that a new
// version exists.

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	updateFeed     = "https://github.com/unafk/unafk/releases/latest/download/host-update.json"
	updateDownload = "https://github.com/unafk/unafk/releases/download/"
	// Where the project lived up to 0.2.2. GitHub redirects it, and release
	// lists keep naming it until hosts that know only this address are gone.
	updateDownloadOld = "https://github.com/karvidsson/unafk/releases/download/"
	releasesPage      = "https://github.com/unafk/unafk/releases/latest"
	// The public half of the release key (scripts/sign-update.sh has the other).
	updateKey = "AIHw/uvuFXfdboJUhGU5XCX/Fgp+/ksED7Px4b3KJWo="

	updateEvery    = 6 * time.Hour
	updateTick     = 5 * time.Minute
	updateFirst    = time.Minute
	updateMaxBytes = 300 << 20
)

// errByHand means this copy of the host cannot replace itself: the person has
// to install the new version.
var errByHand = errors.New("this copy cannot update itself")

type updateAsset struct {
	URL    string `json:"url"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

type updateList struct {
	Version string                 `json:"version"`
	Assets  map[string]updateAsset `json:"assets"`
}

// What the menu shows about updates.
type updateState struct {
	Version string `json:"version"` // a newer version that exists, or ""
	// State is "" (nothing to do), "ready" (can be installed), "installing",
	// "byhand" (has to be installed by the person) or "failed".
	State string `json:"state"`
	Auto  bool   `json:"auto"`
	URL   string `json:"url"`
}

var (
	updMu      sync.Mutex
	updList    *updateList
	updState   string
	updChecked time.Time
	updFailed  string // a version whose install failed; not tried again by itself
	updBusy    bool
	updKick    = make(chan bool, 1) // true: install even though "by itself" is off
)

func updateFeedURL() string {
	if u := os.Getenv("UNAFK_UPDATE_URL"); u != "" {
		return u
	}
	return updateFeed
}

// downloadAllowed reports whether an update may be fetched from url: only the
// project's release files, or, when a test feed is set, files next to it.
func downloadAllowed(url string) bool {
	if strings.HasPrefix(url, updateDownload) || strings.HasPrefix(url, updateDownloadOld) {
		return true
	}
	if feed := os.Getenv("UNAFK_UPDATE_URL"); feed != "" {
		return strings.HasPrefix(url, feed[:strings.LastIndex(feed, "/")+1])
	}
	return false
}

// newer reports whether version a is later than b. Versions are dotted
// numbers; anything else counts as zero.
func newer(a, b string) bool {
	pa, pb := strings.Split(a, "."), strings.Split(b, ".")
	for i := 0; i < len(pa) || i < len(pb); i++ {
		var x, y int
		if i < len(pa) {
			x, _ = strconv.Atoi(pa[i])
		}
		if i < len(pb) {
			y, _ = strconv.Atoi(pb[i])
		}
		if x != y {
			return x > y
		}
	}
	return false
}

func fetch(url string, limit int64) ([]byte, error) {
	client := &http.Client{Timeout: 10 * time.Minute}
	resp, err := client.Get(url)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%s: %s", url, resp.Status)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("%s: larger than %d bytes", url, limit)
	}
	return data, nil
}

// verifyList checks the signature over the exact bytes of the list.
func verifyList(data, sig []byte) (*updateList, error) {
	key, err := base64.StdEncoding.DecodeString(updateKey)
	if err != nil || len(key) != ed25519.PublicKeySize {
		return nil, errors.New("bad update key")
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(sig)))
	if err != nil || !ed25519.Verify(ed25519.PublicKey(key), data, raw) {
		return nil, errors.New("the update list is not signed by the release key")
	}
	var l updateList
	if err := json.Unmarshal(data, &l); err != nil {
		return nil, err
	}
	return &l, nil
}

// checkUpdate reads the signed list and remembers it if it names a newer version.
func checkUpdate() {
	feed := updateFeedURL()
	data, err := fetch(feed, 1<<20)
	var sig []byte
	if err == nil {
		sig, err = fetch(feed+".sig", 4096)
	}
	var l *updateList
	if err == nil {
		l, err = verifyList(data, sig)
	}
	updMu.Lock()
	defer updMu.Unlock()
	updChecked = time.Now()
	if err != nil {
		log.Printf("update check: %v", err)
		return
	}
	if !newer(l.Version, version) {
		updList, updState = nil, ""
		return
	}
	if updList == nil || updList.Version != l.Version {
		log.Printf("update: version %s is out (this is %s)", l.Version, version)
		updState = "ready"
	}
	updList = l
}

// assetFor picks this machine's build from the list.
func assetFor(l *updateList) (updateAsset, bool) {
	for _, k := range []string{runtime.GOOS + "-" + runtime.GOARCH, runtime.GOOS + "-universal"} {
		if a, ok := l.Assets[k]; ok {
			return a, true
		}
	}
	return updateAsset{}, false
}

// installNow downloads the remembered version, checks it and hands it to
// installUpdate, which does not return if all went well.
func installNow() {
	updMu.Lock()
	l := updList
	if l == nil || updBusy {
		updMu.Unlock()
		return
	}
	updBusy, updState = true, "installing"
	updMu.Unlock()

	err := func() error {
		a, ok := assetFor(l)
		if !ok {
			return fmt.Errorf("%w: version %s has no build for %s %s", errByHand, l.Version, runtime.GOOS, runtime.GOARCH)
		}
		if !downloadAllowed(a.URL) {
			return fmt.Errorf("refusing to download from %s", a.URL)
		}
		if a.Size <= 0 || a.Size > updateMaxBytes {
			return fmt.Errorf("unreasonable size %d", a.Size)
		}
		data, err := fetch(a.URL, a.Size)
		if err != nil {
			return err
		}
		sum := sha256.Sum256(data)
		if int64(len(data)) != a.Size || !strings.EqualFold(hex.EncodeToString(sum[:]), a.SHA256) {
			return errors.New("the download does not match the signed list")
		}
		f, err := os.CreateTemp("", "unafk-update-*")
		if err != nil {
			return err
		}
		defer os.Remove(f.Name())
		if _, err := f.Write(data); err != nil {
			f.Close()
			return err
		}
		f.Close()
		log.Printf("update: installing %s", l.Version)
		return installUpdate(f.Name(), l.Version)
	}()

	updMu.Lock()
	updBusy = false
	if errors.Is(err, errByHand) {
		updState = "byhand"
	} else {
		updState, updFailed = "failed", l.Version
	}
	updMu.Unlock()
	log.Printf("update to %s: %v", l.Version, err)
	if errors.Is(err, errByHand) {
		notify("unafk host", fmt.Sprintf("Version %s is out. This copy cannot update itself: install it from unafk.app.", l.Version))
	}
}

func idle() bool {
	stMu.Lock()
	defer stMu.Unlock()
	return len(peers) == 0
}

// watchUpdates looks for a new version now and then, and installs it when
// that is wanted and nobody is connected.
func watchUpdates() {
	timer := time.NewTimer(updateFirst)
	for {
		forced := false
		select {
		case forced = <-updKick:
		case <-timer.C:
		}
		updMu.Lock()
		due := time.Since(updChecked) >= updateEvery
		updMu.Unlock()
		if due || forced {
			checkUpdate()
		}
		updMu.Lock()
		ready := updList != nil && (updState == "ready" || (forced && updState == "failed")) && (forced || updList.Version != updFailed)
		updMu.Unlock()
		stMu.Lock()
		auto := cfg.Updates
		stMu.Unlock()
		if ready && (forced || (auto && idle())) {
			installNow()
		}
		timer.Reset(updateTick)
	}
}

// uiUpdate is the part of the interface's state that is about updates.
func uiUpdate(auto bool) updateState {
	updMu.Lock()
	defer updMu.Unlock()
	s := updateState{Auto: auto, State: updState, URL: releasesPage}
	if updList != nil {
		s.Version = updList.Version
	}
	return s
}
