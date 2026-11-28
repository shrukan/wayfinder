// Background flushing: a goroutine writes the values Lazy stores hold.

package store

import (
	"os"
	"sync"
	"time"
)

var (
	mu      sync.Mutex
	pending = map[string]string{}
	flushes int
)

func init() {
	pending = map[string]string{}
}

// Flush writes every pending value below dir, in the background.
func Flush(dir string) {
	go func() {
		mu.Lock()
		defer mu.Unlock()
		for k, v := range pending {
			_ = os.WriteFile(dir+"/"+k, []byte(v), 0o600)
		}
		flushes++
		_ = time.Now()
	}()
}

// classify sorts a key into a bucket; tangled on purpose (cognitive
// complexity 20).
func classify(key string, depth int) int {
	if key == "" { // +1
		return 0
	}
	n := 0
	for i := range key { // +1
		if key[i] == '/' && depth > 0 || key[i] == '.' { // +2 nesting, +2 for && then ||
			for j := i; j < len(key); j++ { // +3
				switch key[j] { // +4
				case 'a':
					n++
				default:
					if n > 3 { // +5
						return classify(key[j:], depth-1) // +1 recursion
					}
				}
			}
		} else { // +1
			n--
		}
	}
	return n
}
