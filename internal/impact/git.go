package impact

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

// change is what happened to one Go file since the base: the lines of the
// file as it is now that are new or changed, and whether the whole file is
// new or gone.
type change struct {
	lines   map[int]bool
	added   bool // not in the base
	deleted bool // in the base, not now
	rel     string
}

// since is what the comparison runs against: the ref named or found, the
// commit the branch left it at, and how many commits came after.
type since struct {
	ref     string
	full    string // the merge-base
	base    string // the merge-base, abbreviated
	commits int
}

func git(ctx context.Context, dir string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "git", args...)
	cmd.Dir = dir
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(errb.String())
		if msg == "" {
			msg = err.Error()
		}

		return "", fmt.Errorf("git %s: %s", strings.Join(args, " "), msg)
	}

	return out.String(), nil
}

// defaultBranch is the branch a pull request goes to: origin's HEAD, else
// a local main or master.
func defaultBranch(ctx context.Context, top string) (string, error) {
	if out, err := git(ctx, top, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"); err == nil {
		return strings.TrimSpace(out), nil
	}

	for _, b := range []string{"main", "master"} {
		if _, err := git(ctx, top, "rev-parse", "--verify", "--quiet", b); err == nil {
			return b, nil
		}
	}

	return "", errors.New("no default branch (no origin/HEAD, main or master): name the base, as `impact <ref>`")
}

// changes are the Go files that differ from where HEAD left ref, the
// changes not committed yet included, and files not tracked yet; keyed by
// absolute path.
func changes(ctx context.Context, top, ref string) (map[string]*change, *since, error) {
	if ref == "" {
		var err error
		if ref, err = defaultBranch(ctx, top); err != nil {
			return nil, nil, err
		}
	}

	mb, err := git(ctx, top, "merge-base", "HEAD", ref)
	if err != nil {
		return nil, nil, err
	}

	mb = strings.TrimSpace(mb)
	s := &since{ref: ref, full: mb, base: mb}
	if len(s.base) > 7 {
		s.base = s.base[:7]
	}

	if n, err := git(ctx, top, "rev-list", "--count", mb+"..HEAD"); err == nil {
		s.commits, _ = strconv.Atoi(strings.TrimSpace(n))
	}

	diff, err := git(ctx, top, "-c", "core.quotePath=false", "diff", "--unified=0", "--no-color", "--no-ext-diff", "--no-renames", mb, "--", "*.go")
	if err != nil {
		return nil, nil, err
	}

	out := parseDiff(top, diff)
	untracked, err := git(ctx, top, "ls-files", "-z", "--others", "--exclude-standard", "--", "*.go")
	if err != nil {
		return nil, nil, err
	}

	for _, rel := range strings.Split(untracked, "\x00") {
		if rel == "" {
			continue
		}

		out[filepath.Join(top, rel)] = &change{lines: map[int]bool{}, added: true, rel: rel}
	}

	return out, s, nil
}

// parseDiff reads `git diff --unified=0`: per file, the lines on the new
// side that hunks add or change, and the line a pure deletion happened at.
func parseDiff(top, diff string) map[string]*change {
	out := map[string]*change{}
	var cur *change
	var oldPath string
	sc := bufio.NewScanner(strings.NewReader(diff))
	sc.Buffer(make([]byte, 1024*1024), 64*1024*1024)
	for sc.Scan() {
		line := sc.Text()
		switch {
		case strings.HasPrefix(line, "--- "):
			oldPath = diffPath(line, "--- ", "a/")
		case strings.HasPrefix(line, "+++ "):
			newPath := diffPath(line, "+++ ", "b/")
			cur = &change{lines: map[int]bool{}}
			switch {
			case newPath == "/dev/null":
				cur.deleted, cur.rel = true, oldPath
			case oldPath == "/dev/null":
				cur.added, cur.rel = true, newPath
			default:
				cur.rel = newPath
			}

			out[filepath.Join(top, cur.rel)] = cur
		case strings.HasPrefix(line, "@@ ") && cur != nil:
			start, count := hunkNew(line)
			if count == 0 {
				// lines removed after start: the code now at start+1 was
				// next to them
				cur.lines[start+1] = true
				continue
			}

			for i := start; i < start+count; i++ {
				cur.lines[i] = true
			}
		}
	}

	return out
}

// diffPath is the path of a "--- a/…" or "+++ b/…" line; git ends one that
// has a space with a tab.
func diffPath(line, marker, side string) string {
	path := strings.TrimSuffix(strings.TrimPrefix(line, marker), "\t")
	return strings.TrimPrefix(path, side)
}

// hunkNew reads the new side of a hunk header, "@@ -a,b +c,d @@".
func hunkNew(header string) (start, count int) {
	fields := strings.Fields(header)
	if len(fields) < 3 {
		return 0, 0
	}

	spec := strings.TrimPrefix(fields[2], "+")
	count = 1
	if i := strings.IndexByte(spec, ','); i >= 0 {
		count, _ = strconv.Atoi(spec[i+1:])
		spec = spec[:i]
	}

	start, _ = strconv.Atoi(spec)
	return start, count
}

// atBase is the file as it was at the merge-base, or nil.
func atBase(ctx context.Context, top, base, rel string) []byte {
	out, err := git(ctx, top, "show", base+":"+filepath.ToSlash(rel))
	if err != nil {
		return nil
	}

	return []byte(out)
}
