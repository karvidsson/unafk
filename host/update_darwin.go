package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

// ownRequirement is what macOS calls this copy's designated requirement: who
// signed it. A build signed by the same identity satisfies it; so does
// nothing else. macOS ties the Screen Recording and Accessibility approvals
// to it, so a build that does not satisfy it would also lose those approvals
// and leave a remote viewer with a test pattern.
func ownRequirement(app string) (string, error) {
	out, err := exec.Command("/usr/bin/codesign", "-d", "-r-", app).CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("codesign: %v", err)
	}
	for _, line := range strings.Split(string(out), "\n") {
		// An ad hoc signature is only the hash of this very build, which no
		// other build can match.
		if strings.Contains(line, "designated => cdhash ") {
			return "", fmt.Errorf("%w: it is signed ad hoc", errByHand)
		}
		if req, ok := strings.CutPrefix(line, "designated => "); ok {
			return req, nil
		}
	}
	return "", fmt.Errorf("%w: it is not signed", errByHand)
}

// installUpdate replaces this app with the one in the downloaded zip and
// starts it. It returns only if that failed.
func installUpdate(zip, ver string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	if exe, err = filepath.EvalSymlinks(exe); err != nil {
		return err
	}
	app := filepath.Dir(filepath.Dir(filepath.Dir(exe)))
	if !strings.HasSuffix(app, ".app") || strings.Contains(app, "/AppTranslocation/") {
		return fmt.Errorf("%w: it does not run from an app in a folder", errByHand)
	}
	req, err := ownRequirement(app)
	if err != nil {
		return err
	}
	// Unpack next to the app, so the swap is a rename on the same volume.
	tmp, err := os.MkdirTemp(filepath.Dir(app), ".unafk-update-")
	if err != nil {
		return fmt.Errorf("%w: %v", errByHand, err)
	}
	if out, err := exec.Command("/usr/bin/ditto", "-x", "-k", zip, tmp).CombinedOutput(); err != nil {
		os.RemoveAll(tmp)
		return fmt.Errorf("unpack: %v: %s", err, out)
	}
	fresh := filepath.Join(tmp, "unafk-host.app")
	if out, err := exec.Command("/usr/bin/codesign", "--verify", "--deep", "--strict", "-R="+req, fresh).CombinedOutput(); err != nil {
		os.RemoveAll(tmp)
		return fmt.Errorf("%w: version %s is signed differently from this copy (%s)", errByHand, ver, strings.TrimSpace(string(out)))
	}
	old := filepath.Join(tmp, "previous.app")
	if err := os.Rename(app, old); err != nil {
		os.RemoveAll(tmp)
		return fmt.Errorf("%w: %v", errByHand, err)
	}
	if err := os.Rename(fresh, app); err != nil {
		os.Rename(old, app)
		os.RemoveAll(tmp)
		return err
	}
	os.RemoveAll(tmp)
	// Start the new copy once this one has gone and let go of the port.
	start := exec.Command("/bin/sh", "-c", `sleep 1; exec /usr/bin/open -n "$0"`, app)
	start.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := start.Start(); err != nil {
		return err
	}
	os.Exit(0)
	return nil
}
