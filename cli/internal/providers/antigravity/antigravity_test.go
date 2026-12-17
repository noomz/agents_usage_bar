package antigravity

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strconv"
	"testing"
	"time"

	"github.com/noomz/agents_usage_bar/cli/internal/domain"
	"github.com/noomz/agents_usage_bar/cli/internal/paths"
	"github.com/noomz/agents_usage_bar/cli/internal/provider"
)

func TestFetchGroupedQuota(t *testing.T) {
	p := fakeCLI(t, `[ "$PWD" = / ] && [ "$*" = '--print /usage --output-format json --print-timeout 8s' ] || exit 1
exec /bin/cat "$HOME/usage.json"`)
	data, err := os.ReadFile("../../../../AgentsUsageBarTests/ProvidersAntigravityTests/Fixtures/usage.json")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(p.home, "usage.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	snap, status, err := p.Fetch(context.Background(), now)
	if err != nil || status.Kind != domain.OK(now).Kind {
		t.Fatalf("fetch status=%+v, err=%v", status, err)
	}
	var names []string
	var used, durations []float64
	for _, w := range snap.QuotaWindows {
		names = append(names, w.Name)
		if w.Utilization == nil || w.Duration == nil {
			t.Fatalf("incomplete window: %+v", w)
		}
		used = append(used, *w.Utilization)
		durations = append(durations, *w.Duration)
	}
	if !reflect.DeepEqual(names, []string{"Gemini Models 7d", "Gemini Models 5h", "Claude and GPT models 7d", "Claude and GPT models 5h"}) ||
		!reflect.DeepEqual(used, []float64{0.25, 0, 1, 0.5}) || !reflect.DeepEqual(durations, []float64{604800, 18000, 604800, 18000}) {
		t.Fatalf("quota windows: %v, used: %v, durations: %v", names, used, durations)
	}
	wantReset := time.Date(2026, 11, 20, 14, 0, 19, 123000000, time.UTC)
	if reset := snap.QuotaWindows[3].ResetsAt; reset == nil || !reset.Equal(wantReset) {
		t.Fatalf("reset = %v, want %v", reset, wantReset)
	}
	if snap.TokensToday == nil || *snap.TokensToday != 0 || snap.CostTodayUSD != nil || snap.Quota == nil || snap.Quota.Used != 1 {
		t.Fatalf("wrong totals or aggregate quota: %+v", snap)
	}
	if caps := p.Capabilities(); !caps.HasTokens || caps.HasCost || !caps.HasQuota {
		t.Fatalf("capabilities: %+v", caps)
	}
}

func TestFetchDoesNotLaunchWithoutLogin(t *testing.T) {
	p := fakeCLI(t, "exit 1")
	if err := os.Remove(filepath.Join(p.home, ".gemini", "antigravity-cli", "antigravity-oauth-token")); err != nil {
		t.Fatal(err)
	}
	snap, status, err := p.Fetch(context.Background(), time.Now())
	if err != nil || status.Kind != domain.Unauthenticated().Kind || snap.Quota != nil {
		t.Fatalf("signed out: snapshot=%+v, status=%+v, err=%v", snap, status, err)
	}
}

func TestKeychainLoginCountsWithoutTokenFile(t *testing.T) {
	p := fakeCLI(t, `exec /bin/cat "$HOME/usage.json"`)
	if err := os.Remove(filepath.Join(p.home, ".gemini", "antigravity-cli", "antigravity-oauth-token")); err != nil {
		t.Fatal(err)
	}
	p.keychainLogin = func() bool { return true }
	data, err := os.ReadFile("../../../../AgentsUsageBarTests/ProvidersAntigravityTests/Fixtures/usage.json")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(p.home, "usage.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	snap, status, err := p.Fetch(context.Background(), now)
	if err != nil || status.Kind != domain.OK(now).Kind || len(snap.QuotaWindows) != 4 {
		t.Fatalf("keychain login: snapshot=%+v, status=%+v, err=%v", snap, status, err)
	}
}

func TestFetchErrors(t *testing.T) {
	for _, tc := range []struct {
		name, script string
		want         domain.ProviderErrorKind
	}{
		{"missing quota", `printf '%s' '{"status":"SUCCESS","response":"No usage available"}'`, domain.ErrDecode},
		{"command failure", "exit 1", domain.ErrUnknown},
		{"hang", "exec /bin/sleep 60", domain.ErrNetwork},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p := fakeCLI(t, tc.script)
			if tc.name == "hang" {
				p.timeout = 200 * time.Millisecond
			}
			_, _, err := p.Fetch(context.Background(), time.Now())
			var failure domain.ProviderError
			if !errors.As(err, &failure) || failure.Kind != tc.want {
				t.Fatalf("error = %v, want %v", err, tc.want)
			}
		})
	}
}

func fakeCLI(t *testing.T, script string) *Provider {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("requires /bin/sh")
	}
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, "agy"), []byte("#!/bin/sh\n"+script+"\n"), 0700); err != nil {
		t.Fatal(err)
	}
	root := filepath.Join(home, ".gemini", "antigravity-cli")
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "antigravity-oauth-token"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	p := Build(provider.Env{Paths: paths.Layout{Home: home}, Getenv: func(string) string { return home }})
	if p == nil {
		t.Fatal("didn't discover agy on PATH")
	}
	return p.(*Provider)
}

func TestFetchIncludesTodaysTranscriptTokens(t *testing.T) {
	p := fakeCLI(t, `exec /bin/cat "$HOME/usage.json"`)
	data, err := os.ReadFile("../../../../AgentsUsageBarTests/ProvidersAntigravityTests/Fixtures/usage.json")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(p.home, "usage.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 12, 17, 15, 4, 0, 0, time.FixedZone("ICT", 7*3600))
	writeTranscript(t, p.home, "today", ""+
		plannerLine("2026-12-17T02:00:00Z", 10, 20, 3)+
		`{"type":"GENERIC","created_at":"2026-12-17T02:00:01Z","input_tokens":1000,"output_tokens":1000,"cache_read_tokens":1000}`+"\n"+
		plannerLine("2026-12-16T16:00:00Z", 1000, 0, 0)+
		plannerLine("2026-12-17T17:30:00Z", 1000, 0, 0)+
		`{"type":"PLANNER_RESPONSE","created_at":"2026-12-17T03:00:00Z","input_tokens":2.0,"output_tokens":4,"cache_read_tokens":-5}`+"\n"+
		`{"type": "PLANNER_RESPONSE","created_at":"2026-12-17T03:00:01Z","input_tokens":9,"output_tokens":9,"cache_read_tokens":9}`+"\n")
	writeTranscript(t, p.home, "other", plannerLine("2026-12-17T04:00:00Z", 1, 2, 4))
	short := filepath.Join(p.home, ".gemini", "antigravity-cli", "brain", "today", ".system_generated", "logs", "transcript.jsonl")
	if err := os.WriteFile(short, []byte(plannerLine("2026-12-17T02:00:00Z", 999999, 0, 0)), 0600); err != nil {
		t.Fatal(err)
	}
	linked := filepath.Join(p.home, ".gemini", "antigravity-cli", "brain", "linked", ".system_generated", "logs")
	if err := os.MkdirAll(linked, 0700); err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(p.home, "outside.jsonl")
	if err := os.WriteFile(outside, []byte(plannerLine("2026-12-17T02:00:00Z", 999999, 0, 0)), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(linked, "transcript_full.jsonl")); err != nil {
		t.Fatal(err)
	}

	snap, status, err := p.Fetch(context.Background(), now)
	if err != nil || status.Kind != domain.OK(now).Kind {
		t.Fatalf("fetch status=%+v err=%v", status, err)
	}
	// 10+20+3 today, 2.0+4 with the negative cache dropped, and 1+2+4 in the other file.
	if snap.TokensToday == nil || *snap.TokensToday != 46 || len(snap.QuotaWindows) != 4 {
		t.Fatalf("tokens=%v windows=%d", snap.TokensToday, len(snap.QuotaWindows))
	}
}

func plannerLine(stamp string, in, cache, out int) string {
	return `{"type":"PLANNER_RESPONSE","created_at":"` + stamp + `","input_tokens":` + strconv.Itoa(in) +
		`,"output_tokens":` + strconv.Itoa(out) + `,"cache_read_tokens":` + strconv.Itoa(cache) + "}\n"
}

func writeTranscript(t *testing.T, home, id, body string) {
	t.Helper()
	dir := filepath.Join(home, ".gemini", "antigravity-cli", "brain", id, ".system_generated", "logs")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "transcript_full.jsonl"), []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
}
