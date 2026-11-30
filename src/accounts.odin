package app

import "core:log"

// More than one account: app.auth is the one signed in, app.accounts the others
// saved beside it in auth.json, to switch to from Settings → Account.

// Makes the account the user just approved the one signed in. One already saved
// gets the new tokens; the one signed in before is kept to switch back to.
account_signed_in :: proc(app: ^App, a: Auth) {
	account_forget(app, a.user_id)
	if app.signed_in {
		if app.auth.user_id == a.user_id {
			destroy_auth(app.auth)
		} else {
			account_keep(app, app.auth)
		}
	}
	app.auth = a
	app.signed_in = true
	account_started(app)
}

// Switches to saved account `i`.
account_switch :: proc(app: ^App, i: int) {
	if i < 0 || i >= len(app.accounts) {
		return
	}
	next := app.accounts[i]
	ordered_remove(&app.accounts, i)
	if app.signed_in {
		account_keep(app, app.auth)
	}
	app.auth = next
	app.signed_in = true
	log.infof("switched to %s", log_private(app.auth.login))
	account_started(app)
}

// Forgets saved account `i`, keeping the one signed in.
account_remove :: proc(app: ^App, i: int) {
	if i < 0 || i >= len(app.accounts) {
		return
	}
	destroy_auth(app.accounts[i])
	ordered_remove(&app.accounts, i)
	accounts_save(app)
}

// Signs out of the account signed in: to the next one saved, if there is one.
// Reports whether one was left to switch to.
account_sign_out :: proc(app: ^App) -> (switched: bool) {
	if len(app.accounts) == 0 {
		return false
	}
	next := app.accounts[0]
	ordered_remove(&app.accounts, 0)
	destroy_auth(app.auth)
	app.auth = next
	account_started(app)
	return true
}

// How many rows Settings → Account has: the account signed in, each saved one,
// and adding another while there's room.
account_rows :: proc(app: ^App) -> int {
	return 1 + len(app.accounts) + (1 if len(app.accounts) < MAX_ACCOUNTS - 1 else 0)
}

accounts_destroy :: proc(app: ^App) {
	for a in app.accounts {
		destroy_auth(a)
	}
	delete(app.accounts)
}

// Saves who's signed in, and the others.
accounts_save :: proc(app: ^App) {
	if app.signed_in {
		save_auth(app.auth, app.accounts[:])
	}
}

// A token a job refreshed, or found revoked, for an account that isn't the one
// signed in (it was switched from while the job ran). True if it was one of the
// saved accounts' and is now dealt with.
account_checked_elsewhere :: proc(app: ^App, check: Auth_Check, job_auth: Auth) -> bool {
	if job_auth.user_id == "" || job_auth.user_id == app.auth.user_id {
		return false
	}
	for &a in app.accounts {
		if a.user_id != job_auth.user_id {
			continue
		}
		if check == .Refreshed {
			destroy_auth(a)
			a = clone_auth(job_auth)
			accounts_save(app)
		}
		return true
	}
	// An account since removed, or one never kept: nothing to update.
	return true
}

// Keeps `a` among the others, newest first, within MAX_ACCOUNTS.
@(private = "file")
account_keep :: proc(app: ^App, a: Auth) {
	inject_at(&app.accounts, 0, a)
	for len(app.accounts) > MAX_ACCOUNTS - 1 {
		destroy_auth(pop(&app.accounts))
	}
}

@(private = "file")
account_forget :: proc(app: ^App, user_id: string) {
	for i := len(app.accounts) - 1; i >= 0; i -= 1 {
		if app.accounts[i].user_id == user_id {
			destroy_auth(app.accounts[i])
			ordered_remove(&app.accounts, i)
		}
	}
}

// Everything that's per account starts over for the one now signed in.
@(private = "file")
account_started :: proc(app: ^App) {
	accounts_save(app)
	user_emotes_clear(&app.assets.user_emotes)
	user_emotes_request(app)
	browse_clear(app)
	browse_refresh(app)
	if app.screen == .Watch && app.watch.channel != "" {
		// Chat, the stream and EventSub all go by the account.
		watch_start_over(app, app.watch.channel)
	}
}
