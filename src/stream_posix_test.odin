#+build linux, darwin
package app

import "core:os"
import "core:slice"
import "core:testing"

@(test)
streamlink_env_keeps_the_rest :: proc(t: ^testing.T) {
	env, ok := streamlink_env()
	testing.expect(t, ok)
	testing.expect(t, slice.contains(env, "PYTHONUNBUFFERED=1"))
	// Where streamlink is found, and the rest.
	current, err := os.environ(context.temp_allocator)
	testing.expect(t, err == nil && len(current) > 0)
	for v in current {
		if len(v) >= 5 && v[:5] == "PATH=" {
			testing.expect(t, slice.contains(env, v))
		}
	}
	testing.expect(t, len(env) >= len(current))
}
