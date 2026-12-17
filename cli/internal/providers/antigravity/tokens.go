package antigravity

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"time"
)

const transcriptName = "transcript_full.jsonl"

var plannerMarker = []byte(`"type":"PLANNER_RESPONSE"`)

// TodayTokens sums planner responses in the local calendar day of now.
// Each response counts input_tokens + output_tokens + cache_read_tokens, the
// same parts Claude counts. The short transcript.jsonl copy is not read.
// Nil means the brain directory is missing or unreadable. A present directory
// with nothing from today is zero.
func TodayTokens(home string, now time.Time) *int {
	return tokensToday(home, now)
}

func tokensToday(home string, now time.Time) *int {
	root := filepath.Join(home, ".gemini", "antigravity-cli", "brain")
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return nil
	}
	start := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location())
	end := start.AddDate(0, 0, 1)
	total := 0
	walkErr := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			if path == root {
				return err
			}
			if d != nil && d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if d.Type()&os.ModeSymlink != 0 {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if d.IsDir() || !d.Type().IsRegular() || !isTranscript(path) {
			return nil
		}
		n, ok := sumTranscript(path, start, end)
		if ok {
			total += n
		}
		return nil
	})
	if walkErr != nil {
		return nil
	}
	return &total
}

func isTranscript(path string) bool {
	if filepath.Base(path) != transcriptName {
		return false
	}
	logs := filepath.Dir(path)
	return filepath.Base(logs) == "logs" && filepath.Base(filepath.Dir(logs)) == ".system_generated"
}

const maxTranscriptLine = 4 << 20

func sumTranscript(path string, start, end time.Time) (int, bool) {
	f, err := os.Open(path)
	if err != nil {
		return 0, false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return 0, false
	}
	r := bufio.NewReaderSize(f, 64*1024)
	total := 0
	for {
		line, err := nextTranscriptLine(r)
		if len(line) > 0 {
			n, ok := plannerTokens(line, start, end)
			if ok {
				total += n
			}
		}
		if err == io.EOF {
			return total, true
		}
		if err != nil {
			return total, true
		}
	}
}

// nextTranscriptLine returns the next line without its newline. A line longer
// than maxTranscriptLine is discarded so a huge tool row cannot drop the
// planner responses after it.
func nextTranscriptLine(r *bufio.Reader) ([]byte, error) {
	var buf []byte
	skipped := false
	for {
		frag, err := r.ReadSlice('\n')
		if !skipped && overflows(len(buf), len(frag), maxTranscriptLine) {
			skipped = true
			buf = nil
		}
		if !skipped && len(frag) > 0 {
			buf = append(buf, frag...)
		}
		if err == bufio.ErrBufferFull {
			continue
		}
		if skipped {
			return nil, err
		}
		return trimNL(buf), err
	}
}

func overflows(have, add, max int) bool {
	return have > max || add > max-have
}

func trimNL(b []byte) []byte {
	if len(b) > 0 && b[len(b)-1] == '\n' {
		b = b[:len(b)-1]
	}
	if len(b) > 0 && b[len(b)-1] == '\r' {
		b = b[:len(b)-1]
	}
	return b
}

func plannerTokens(line []byte, start, end time.Time) (int, bool) {
	if !bytes.Contains(line, plannerMarker) {
		return 0, false
	}
	var top map[string]json.RawMessage
	if json.Unmarshal(line, &top) != nil {
		return 0, false
	}
	var kind, stamp string
	if json.Unmarshal(top["type"], &kind) != nil || kind != "PLANNER_RESPONSE" {
		return 0, false
	}
	if json.Unmarshal(top["created_at"], &stamp) != nil || stamp == "" {
		return 0, false
	}
	t, err := time.Parse(time.RFC3339Nano, stamp)
	if err != nil {
		return 0, false
	}
	if t.Before(start) || !t.Before(end) {
		return 0, false
	}
	return whole(top["input_tokens"]) + whole(top["output_tokens"]) + whole(top["cache_read_tokens"]), true
}

// whole accepts a non-negative JSON number that is an integer, including 2.0.
func whole(raw json.RawMessage) int {
	var n float64
	if len(raw) == 0 || json.Unmarshal(raw, &n) != nil || n < 0 || n != float64(int64(n)) {
		return 0
	}
	if n > float64(int(^uint(0)>>1)) {
		return 0
	}
	return int(n)
}
