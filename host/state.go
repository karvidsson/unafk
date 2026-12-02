package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// version is shown in the menu and in setup. Keep it in step with the
// Info.plist written by scripts/build-host.sh.
const version = "0.2"

// What the person at this Mac has chosen, kept across restarts.
type settings struct {
	Sound     bool `json:"sound"`     // send what the Mac plays
	Awake     bool `json:"awake"`     // keep the display on while the host runs
	SetupDone bool `json:"setupDone"` // first-run setup was finished
}

// A peer is one device that is connected: it has at least one picture open.
// A device opens a new connection for every screen it looks at, so a peer
// outlives its connections by a few seconds; otherwise switching screens
// would look like leaving and coming back.
type peer struct {
	name      string
	since     time.Time
	video     map[int]context.CancelFunc
	audio     map[int]context.CancelFunc
	lastInput atomic.Int64 // UnixNano of the last mouse or key message
	leave     *time.Timer
}

const (
	peerGrace       = 5 * time.Second  // how long a peer without a picture still counts as connected
	controlWindow   = 30 * time.Second // input this recent means the peer is controlling, not only viewing
	endedWindow     = 6 * time.Second  // how long a peer ended at this Mac is told so instead of let back in
	pauseLength     = time.Hour
	tailscaleRecheck = 20 * time.Second
)

var (
	stMu        sync.Mutex
	cfg         = settings{Sound: true, Awake: true}
	peers       = map[string]*peer{}
	ended       = map[string]time.Time{}
	nextConn    int
	pausedUntil time.Time
	tsIP        string
	tsUp        bool
	awake       *exec.Cmd
)

func settingsPath() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "Application Support", "unafk", "host.json")
}

func loadSettings() {
	data, err := os.ReadFile(settingsPath())
	if err != nil {
		return
	}
	stMu.Lock()
	json.Unmarshal(data, &cfg)
	stMu.Unlock()
}

// saveSettings is called with stMu held.
func saveSettings() {
	data, _ := json.Marshal(cfg)
	os.MkdirAll(filepath.Dir(settingsPath()), 0o755)
	if err := os.WriteFile(settingsPath(), data, 0o600); err != nil {
		log.Printf("settings: %v", err)
	}
}

// refusal says why who may not connect right now: "paused", "ended", or ""
// if it may. A device that is already connected is not shut out by a pause,
// since it opens new connections just to change screen.
func refusal(who string) string {
	stMu.Lock()
	defer stMu.Unlock()
	if t, ok := ended[who]; ok {
		if time.Since(t) < endedWindow {
			return "ended"
		}
		delete(ended, who)
	}
	if time.Now().Before(pausedUntil) && peers[who] == nil {
		return "paused"
	}
	return ""
}

// join records a connection from who. cancel closes it.
func join(who string, audio bool, cancel context.CancelFunc) (*peer, int) {
	stMu.Lock()
	defer stMu.Unlock()
	p := peers[who]
	if p == nil {
		p = &peer{name: who, since: time.Now(), video: map[int]context.CancelFunc{}, audio: map[int]context.CancelFunc{}}
		peers[who] = p
	}
	if p.leave != nil {
		p.leave.Stop()
		p.leave = nil
	}
	nextConn++
	if audio {
		p.audio[nextConn] = cancel
	} else {
		p.video[nextConn] = cancel
	}
	return p, nextConn
}

func (p *peer) part(id int) {
	stMu.Lock()
	defer stMu.Unlock()
	delete(p.video, id)
	delete(p.audio, id)
	if len(p.video) > 0 || p.leave != nil {
		return
	}
	p.leave = time.AfterFunc(peerGrace, func() {
		stMu.Lock()
		gone := peers[p.name] == p && len(p.video) == 0
		if gone {
			delete(peers, p.name)
			for _, c := range p.audio {
				c()
			}
		}
		stMu.Unlock()
		if gone {
			notify("unafk host", fmt.Sprintf("%s disconnected after %s.", p.name, span(time.Since(p.since))))
		}
	})
}

func span(d time.Duration) string {
	if d < time.Minute {
		return "less than a minute"
	}
	if d < time.Hour {
		return fmt.Sprintf("%d min", int(d.Minutes()))
	}
	return fmt.Sprintf("%d h %d min", int(d.Hours()), int(d.Minutes())%60)
}

// endPeer closes every connection of the named device, or of all devices if
// name is empty, and has the device told that the session was ended here.
func endPeer(name string) {
	stMu.Lock()
	var cancels []context.CancelFunc
	for _, p := range peers {
		if name != "" && p.name != name {
			continue
		}
		ended[p.name] = time.Now()
		for _, c := range p.video {
			cancels = append(cancels, c)
		}
		for _, c := range p.audio {
			cancels = append(cancels, c)
		}
		log.Printf("session with %s ended at this Mac", p.name)
	}
	stMu.Unlock()
	for _, c := range cancels {
		c()
	}
}

func setSound(on bool) {
	stMu.Lock()
	cfg.Sound = on
	saveSettings()
	var cancels []context.CancelFunc
	if !on {
		for _, p := range peers {
			for _, c := range p.audio {
				cancels = append(cancels, c)
			}
		}
	}
	stMu.Unlock()
	for _, c := range cancels {
		c()
	}
}

func soundOn() bool {
	stMu.Lock()
	defer stMu.Unlock()
	return cfg.Sound
}

// keepAwake holds the display awake for as long as the host runs, or lets it
// sleep again. A sleeping display captures as black, and once it sleeps macOS
// locks the screen, which would leave a remote viewer at the login window.
func keepAwake(on bool) {
	stMu.Lock()
	defer stMu.Unlock()
	if awake != nil {
		awake.Process.Kill()
		go awake.Wait()
		awake = nil
	}
	if on {
		awake = exec.Command("/usr/bin/caffeinate", "-d", "-i", "-w", fmt.Sprint(os.Getpid()))
		if err := awake.Start(); err != nil {
			log.Printf("caffeinate: %v", err)
			awake = nil
		}
	}
}

func hostName() string {
	name, _ := os.Hostname()
	return strings.TrimSuffix(name, ".local")
}

// uiState is everything the menu, the setup window and the session sign show.
func uiState() []byte {
	type peerState struct {
		Name        string `json:"name"`
		Controlling bool   `json:"controlling"`
		Sound       bool   `json:"sound"`
		Secs        int    `json:"secs"`
	}
	st := struct {
		Name      string      `json:"name"`
		IP        string      `json:"ip"`
		Version   string      `json:"version"`
		Tailscale bool        `json:"tailscale"`
		Screen    bool        `json:"screen"`
		Control   bool        `json:"control"`
		Sound     bool        `json:"sound"`
		Awake     bool        `json:"awake"`
		SetupDone bool        `json:"setupDone"`
		PausedMin int         `json:"pausedMin"`
		Peers     []peerState `json:"peers"`
		Displays  []display   `json:"displays"`
	}{Name: hostName(), Version: version, Screen: canSeeScreen(), Control: canControl(), Peers: []peerState{}, Displays: displays()}
	stMu.Lock()
	st.IP, st.Tailscale = tsIP, tsUp
	st.Sound, st.Awake, st.SetupDone = cfg.Sound, cfg.Awake, cfg.SetupDone
	if left := time.Until(pausedUntil); left > 0 {
		st.PausedMin = int(left.Minutes()) + 1
	}
	now := time.Now()
	for _, p := range peers {
		st.Peers = append(st.Peers, peerState{
			Name:        p.name,
			Controlling: st.Control && now.Sub(time.Unix(0, p.lastInput.Load())) < controlWindow,
			Sound:       len(p.audio) > 0,
			Secs:        int(now.Sub(p.since).Seconds()),
		})
	}
	stMu.Unlock()
	sort.Slice(st.Peers, func(i, j int) bool { return st.Peers[i].Secs > st.Peers[j].Secs })
	out, _ := json.Marshal(st)
	return out
}

// act carries out something chosen in the menu or the setup window.
func act(name, arg string) {
	switch name {
	case "end":
		endPeer(arg)
	case "sound":
		setSound(arg == "1")
	case "awake":
		stMu.Lock()
		cfg.Awake = arg == "1"
		saveSettings()
		stMu.Unlock()
		keepAwake(arg == "1")
	case "pause":
		stMu.Lock()
		if arg == "1" {
			pausedUntil = time.Now().Add(pauseLength)
		} else {
			pausedUntil = time.Time{}
		}
		stMu.Unlock()
		log.Printf("pause: %s", arg)
	case "setupDone":
		stMu.Lock()
		cfg.SetupDone = true
		saveSettings()
		stMu.Unlock()
	case "remove":
		var id uint32
		fmt.Sscan(arg, &id)
		log.Printf("removed virtual display %d from the menu: %v", id, removeVirtualDisplay(id))
	case "restore":
		// Hand the menu bar and Dock back to a screen somebody at the Mac can see.
		for _, d := range displays() {
			if !d.Virtual {
				log.Printf("made display %d the main one again: %v", d.ID, setMainDisplay(d.ID))
				break
			}
		}
	}
}

// watchTailscale keeps tsIP and tsUp current; the listeners themselves are
// started once, in main.
func watchTailscale() {
	for {
		ip, _, err := self()
		stMu.Lock()
		tsUp = err == nil
		if err == nil {
			tsIP = ip
		}
		stMu.Unlock()
		time.Sleep(tailscaleRecheck)
	}
}
