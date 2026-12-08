// updatelist writes host-update.json and host-update.json.sig for a release:
// the list of host builds that running hosts update themselves from, signed
// with the release key (see ../update.go for how a host checks it).
//
//	cd host && go run ./updatelist -version 0.2.0 -dir ../build/release -key ~/.config/unafk/update-signing.key
//
// The key is an Ed25519 private key in PEM form:
//
//	openssl genpkey -algorithm ed25519 -out update-signing.key
//
// Its public half is updateKey in ../update.go. Whoever has the key can make
// every host install what they like, so it stays off the repository, and a
// lost key means hosts have to be updated by hand once.
package main

import (
	"crypto/ed25519"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"flag"
	"fmt"
	"log"
	"os"
	"path/filepath"
)

type asset struct {
	URL    string `json:"url"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

func main() {
	version := flag.String("version", "", "the release, for example 0.2.0")
	dir := flag.String("dir", "", "folder with the release files; the list is written there")
	keyPath := flag.String("key", "", "the release key (PEM)")
	base := flag.String("base", "https://github.com/karvidsson/unafk/releases/download/", "where release files are downloaded from; the project's old address, which hosts up to 0.2.2 insist on and GitHub redirects")
	flag.Parse()
	if *version == "" || *dir == "" || *keyPath == "" {
		flag.Usage()
		os.Exit(2)
	}
	pemData, err := os.ReadFile(*keyPath)
	if err != nil {
		log.Fatal(err)
	}
	block, _ := pem.Decode(pemData)
	if block == nil {
		log.Fatalf("%s is not a PEM file", *keyPath)
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		log.Fatal(err)
	}
	key, ok := parsed.(ed25519.PrivateKey)
	if !ok {
		log.Fatalf("%s is not an Ed25519 key", *keyPath)
	}

	files := map[string]string{
		"darwin-universal": "unafk-host-macos-" + *version + ".zip",
		"linux-amd64":      "unafk-host-linux-amd64.tar.gz",
		"linux-arm64":      "unafk-host-linux-arm64.tar.gz",
	}
	list := struct {
		Version string           `json:"version"`
		Assets  map[string]asset `json:"assets"`
	}{*version, map[string]asset{}}
	for platform, name := range files {
		data, err := os.ReadFile(filepath.Join(*dir, name))
		if err != nil {
			log.Fatal(err)
		}
		sum := sha256.Sum256(data)
		list.Assets[platform] = asset{*base + "v" + *version + "/" + name, hex.EncodeToString(sum[:]), int64(len(data))}
	}
	out, _ := json.MarshalIndent(list, "", "  ")
	out = append(out, '\n')
	sig := base64.StdEncoding.EncodeToString(ed25519.Sign(key, out)) + "\n"
	if err := os.WriteFile(filepath.Join(*dir, "host-update.json"), out, 0o644); err != nil {
		log.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(*dir, "host-update.json.sig"), []byte(sig), 0o644); err != nil {
		log.Fatal(err)
	}
	fmt.Printf("signed the list for %s with key %s\n", *version, base64.StdEncoding.EncodeToString(key.Public().(ed25519.PublicKey)))
}
