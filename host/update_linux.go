package main

import (
	"archive/tar"
	"compress/gzip"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

// installUpdate replaces this program with the unafk-host in the downloaded
// .tar.gz and runs it in this one's place, so the service keeps its process.
// It returns only if that failed.
func installUpdate(archive, ver string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	if exe, err = filepath.EvalSymlinks(exe); err != nil {
		return err
	}
	fresh := exe + ".new"
	out, err := os.OpenFile(fresh, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o755)
	if err != nil {
		// Installed where this user cannot write, for example by a package.
		return fmt.Errorf("%w: %v", errByHand, err)
	}
	defer os.Remove(fresh)
	err = func() error {
		defer out.Close()
		f, err := os.Open(archive)
		if err != nil {
			return err
		}
		defer f.Close()
		gz, err := gzip.NewReader(f)
		if err != nil {
			return err
		}
		tr := tar.NewReader(gz)
		for {
			h, err := tr.Next()
			if err != nil {
				return errors.New("no unafk-host in the download")
			}
			if h.Typeflag == tar.TypeReg && filepath.Base(h.Name) == "unafk-host" {
				_, err = io.Copy(out, io.LimitReader(tr, updateMaxBytes))
				return err
			}
		}
	}()
	if err != nil {
		return err
	}
	// It must at least start and be the version the list promised.
	said, err := exec.Command(fresh, "--version").Output()
	if err != nil || strings.TrimSpace(string(said)) != ver {
		return fmt.Errorf("the new build does not run as version %s (%q, %v)", ver, strings.TrimSpace(string(said)), err)
	}
	if err := os.Rename(fresh, exe); err != nil {
		return err
	}
	return syscall.Exec(exe, os.Args, os.Environ())
}
