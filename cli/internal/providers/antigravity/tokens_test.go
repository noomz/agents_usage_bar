package antigravity

import (
	"bytes"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestTodayTokensIncludesTheLongFallbackHour(t *testing.T) {
	loc, err := time.LoadLocation("America/New_York")
	if err != nil {
		t.Fatal(err)
	}
	// 2026-11-01 is the US fall-back day: local midnight to next midnight is 25h.
	start := time.Date(2026, 11, 1, 0, 0, 0, 0, loc)
	if start.AddDate(0, 0, 1).Sub(start) != 25*time.Hour {
		t.Fatal("expected a 25 hour local day")
	}
	home := t.TempDir()
	late := time.Date(2026, 11, 1, 23, 30, 0, 0, loc)
	next := time.Date(2026, 11, 2, 0, 30, 0, 0, loc)
	writeTranscript(t, home, "c", plannerLine(late.Format(time.RFC3339Nano), 8, 0, 0)+
		plannerLine(next.Format(time.RFC3339Nano), 1000, 0, 0))
	got := TodayTokens(home, late)
	if got == nil || *got != 8 {
		t.Fatalf("tokens=%v", got)
	}
}

func TestTodayTokensKeepsPlannerAfterOverlongLine(t *testing.T) {
	home := t.TempDir()
	now := time.Date(2026, 12, 17, 15, 4, 0, 0, time.FixedZone("ICT", 7*3600))
	var body bytes.Buffer
	body.WriteString(plannerLine("2026-12-17T02:00:00Z", 10, 0, 0))
	body.Write(bytes.Repeat([]byte("x"), maxTranscriptLine+1))
	body.WriteByte('\n')
	body.WriteString(plannerLine("2026-12-17T03:00:00Z", 7, 0, 0))
	writeTranscript(t, home, "c", body.String())
	got := TodayTokens(home, now)
	if got == nil || *got != 17 {
		t.Fatalf("tokens=%v", got)
	}
}

func TestTodayTokensUnreadableBrainIsNil(t *testing.T) {
	home := t.TempDir()
	now := time.Date(2026, 12, 17, 15, 4, 0, 0, time.FixedZone("ICT", 7*3600))
	writeTranscript(t, home, "c", plannerLine("2026-12-17T02:00:00Z", 9, 0, 0))
	root := filepath.Join(home, ".gemini", "antigravity-cli", "brain")
	if err := os.Chmod(root, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(root, 0700) })
	if got := TodayTokens(home, now); got != nil {
		t.Fatalf("tokens=%v, want nil", got)
	}
}

func TestTodayTokensSkipsFifo(t *testing.T) {
	home := t.TempDir()
	now := time.Date(2026, 12, 17, 15, 4, 0, 0, time.FixedZone("ICT", 7*3600))
	writeTranscript(t, home, "real", plannerLine("2026-12-17T02:00:00Z", 5, 0, 0))
	logs := filepath.Join(home, ".gemini", "antigravity-cli", "brain", "pipe", ".system_generated", "logs")
	if err := os.MkdirAll(logs, 0700); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(filepath.Join(logs, transcriptName), 0600); err != nil {
		t.Fatal(err)
	}
	done := make(chan *int, 1)
	go func() { done <- TodayTokens(home, now) }()
	select {
	case got := <-done:
		if got == nil || *got != 5 {
			t.Fatalf("tokens=%v", got)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("walk blocked on a fifo transcript")
	}
}
