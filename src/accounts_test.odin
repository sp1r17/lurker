package app

import "core:os"
import "core:path/filepath"
import "core:testing"

@(private = "file")
with_auth_dir :: proc(t: ^testing.T) -> string {
	dir, err := os.make_directory_temp("", "lurker-auth-test-*", context.allocator)
	testing.expect_value(t, err, nil)
	auth_dir_override = dir
	return dir
}

@(private = "file")
end_auth_dir :: proc(dir: string) {
	auth_dir_override = ""
	_ = os.remove_all(dir)
	delete(dir)
}

@(private = "file")
account :: proc(login, id, token: string) -> Auth {
	return {access_token = token, refresh_token = "r", login = login, user_id = id}
}

// The account signed in and the others round-trip through auth.json; saving
// just the one signed in keeps the others (but not itself among them).
@(private = "file")
accounts_are_saved_together :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	me := account("me", "1", "tok-me")
	alt := account("alt", "2", "tok-alt")
	third := account("third", "3", "tok-third")
	testing.expect(t, save_auth(me, []Auth{alt, third}))
	loaded, ok := load_auth()
	defer destroy_auth(loaded)
	testing.expect(t, ok)
	testing.expect_value(t, loaded.login, "me")
	others := load_other_accounts()
	defer {
		for o in others {
			destroy_auth(o)
		}
		delete(others)
	}
	testing.expect_value(t, len(others), 2)

	// Signing in as one of the others, saved alone (--login): it leaves the
	// others, and the one signed in before joins them.
	testing.expect(t, save_auth(account("alt", "2", "tok-alt-new")))
	again := load_other_accounts()
	defer {
		for o in again {
			destroy_auth(o)
		}
		delete(again)
	}
	testing.expect_value(t, len(again), 2)
	for o in again {
		testing.expect(t, o.user_id != "2")
	}
	testing.expect_value(t, again[0].login, "me")
}

// auth.json from before other accounts still loads.
@(private = "file")
version_1_auth_still_loads :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	path, _ := auth_path()
	_ = os.write_entire_file(path, `{"version":1,"access_token":"a","refresh_token":"b","expires_at":0,"login":"old","user_id":"9"}`)
	a, ok := load_auth()
	defer destroy_auth(a)
	testing.expect(t, ok)
	testing.expect_value(t, a.login, "old")
	others := load_other_accounts()
	defer delete(others)
	testing.expect_value(t, len(others), 0)
}

// A job's refreshed token for an account switched away from updates that
// account, not the one signed in now.
@(private = "file")
stale_refreshes_go_to_their_account :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App
	app.signed_in = true
	app.auth = clone_auth(account("now", "1", "tok-now"))
	defer destroy_auth(app.auth)
	append(&app.accounts, clone_auth(account("before", "2", "tok-before")))
	defer accounts_destroy(&app)

	apply_auth_check(&app, .Refreshed, account("before", "2", "tok-before-refreshed"))
	testing.expect_value(t, app.auth.access_token, "tok-now")
	testing.expect_value(t, app.accounts[0].access_token, "tok-before-refreshed")
	// Revoked elsewhere: the one signed in stays signed in.
	apply_auth_check(&app, .Signed_Out, account("before", "2", ""))
	testing.expect(t, app.signed_in)
	// The one signed in refreshes as before.
	apply_auth_check(&app, .Refreshed, account("now", "1", "tok-now-refreshed"))
	testing.expect_value(t, app.auth.access_token, "tok-now-refreshed")
	others := load_other_accounts()
	defer {
		for o in others {
			destroy_auth(o)
		}
		delete(others)
	}
	testing.expect_value(t, len(others), 1)
	if len(others) == 1 {
		testing.expect_value(t, others[0].access_token, "tok-before-refreshed")
	}
}

// One test for all of them: auth_dir_override is global, and tests run side by
// side.
@(test)
accounts_on_disk :: proc(t: ^testing.T) {
	dir := with_auth_dir(t)
	defer end_auth_dir(dir)
	accounts_are_saved_together(t)
	_ = os.remove(auth_test_file(dir))
	version_1_auth_still_loads(t)
	_ = os.remove(auth_test_file(dir))
	stale_refreshes_go_to_their_account(t)
}

@(private = "file")
auth_test_file :: proc(dir: string) -> string {
	path, _ := filepath.join({dir, "auth.json"}, context.temp_allocator)
	return path
}
