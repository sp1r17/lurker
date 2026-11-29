package app

import "core:sync"
import "core:thread"
import sdl "vendor:sdl3"

// Mostly waiting on the network: a channel's emotes download several at a time.
JOB_WORKERS :: 8

// Background work: downloads and decoding. A job's `run` happens on a worker thread
// and must only touch the job; the main thread then takes it back with jobs_take and
// applies the results.
Job :: struct {
	run:     proc(job: ^Job),
	payload: Job_Payload,
}

Job_Payload :: union {
	Image_Job,
	Emote_Set_Job,
	Badges_Job,
	Streams_Job,
	Categories_Job,
	Search_Job,
	Device_Start_Job,
	Device_Poll_Job,
	User_Job,
	Stream_Info_Job,
	Follow_Job,
	User_Emotes_Job,
	Offline_Follows_Job,
	Vod_Job,
	Vod_Url_Job,
	Vod_Chat_Job,
	Videos_Job,
	Link_Job,
	Vod_Extras_Job,
	Emoji_Job,
	Cache_Prune_Job,
	Notify_Job,
	History_Job,
	Mod_Job,
	Link_Preview_Job,
	Streamer_Job,
	Chat_Log_Job,
	Preview_Job,
	Qualities_Job,
	Update_Check_Job,
	Update_Download_Job,
	Eventsub_Subscribe_Job,
	Card_Follows_Job,
	Category_Follow_Job,
	Ping_Job,
	Latency_Job,
	Points_Job,
	Screenshot_Job,
	Bonus_Job,
	Drops_Job,
	Room_Name_Job,
	Chat_Banner_Job,
	Prediction_Bet_Job,
	Poll_Vote_Job,
	Whispers_Job,
	Whisper_Send_Job,
	Rewards_Job,
}

Jobs :: struct {
	mutex:      sync.Mutex,
	cond:       sync.Cond,
	pending:    [dynamic]^Job,
	done:       [dynamic]^Job,
	stop:       bool,
	wake_event: u32,
	workers:    [JOB_WORKERS]^thread.Thread,
}

jobs_start :: proc(jobs: ^Jobs, wake_event: u32) {
	jobs.wake_event = wake_event
	for &w in jobs.workers {
		w = thread.create_and_start_with_poly_data(jobs, worker, context)
	}
}

// Waits for running jobs to finish. Jobs not taken are freed with `destroy_job`.
jobs_stop :: proc(jobs: ^Jobs) {
	cancel_requests()
	{
		sync.guard(&jobs.mutex)
		jobs.stop = true
		sync.cond_broadcast(&jobs.cond)
	}
	for w in jobs.workers {
		thread.join(w)
		thread.destroy(w)
	}
	for job in jobs.pending {
		destroy_job(job)
	}
	for job in jobs.done {
		destroy_job(job)
	}
	delete(jobs.pending)
	delete(jobs.done)
}

// Queues a job; the jobs system owns it until jobs_take hands it back.
jobs_add :: proc(jobs: ^Jobs, run: proc(job: ^Job), payload: Job_Payload) {
	job := new(Job)
	job^ = {run, payload}
	sync.guard(&jobs.mutex)
	append(&jobs.pending, job)
	sync.cond_signal(&jobs.cond)
}

// Moves finished jobs onto the end of `into`. The caller owns them.
jobs_take :: proc(jobs: ^Jobs, into: ^[dynamic]^Job) {
	sync.guard(&jobs.mutex)
	append(into, ..jobs.done[:])
	clear(&jobs.done)
}

@(private = "file")
worker :: proc(jobs: ^Jobs) {
	http_keep_begin()
	defer http_keep_end()
	for {
		job: ^Job
		{
			sync.guard(&jobs.mutex)
			for len(jobs.pending) == 0 && !jobs.stop {
				sync.cond_wait(&jobs.cond, &jobs.mutex)
			}
			if jobs.stop {
				return
			}
			job = pop_front(&jobs.pending)
		}

		job.run(job)
		free_all(context.temp_allocator)

		{
			sync.guard(&jobs.mutex)
			append(&jobs.done, job)
		}
		e: sdl.Event
		e.type = sdl.EventType(jobs.wake_event)
		// Fails only when SDL's event queue is full; the next job pushes again.
		_ = sdl.PushEvent(&e)
	}
}

destroy_job :: proc(job: ^Job) {
	switch &p in job.payload {
	case Image_Job:
		destroy_image_job(&p)
	case Emote_Set_Job:
		destroy_emote_set_job(&p)
	case Badges_Job:
		destroy_badges_job(&p)
	case Streams_Job:
		destroy_streams_job(&p)
	case Categories_Job:
		destroy_categories_job(&p)
	case Search_Job:
		destroy_search_job(&p)
	case Device_Start_Job:
		destroy_device_start_job(&p)
	case Device_Poll_Job:
		destroy_device_poll_job(&p)
	case User_Job:
		destroy_user_job(&p)
	case Stream_Info_Job:
		destroy_stream_info_job(&p)
	case Follow_Job:
		destroy_follow_job(&p)
	case User_Emotes_Job:
		destroy_user_emotes_job(&p)
	case Offline_Follows_Job:
		destroy_offline_follows_job(&p)
	case Vod_Job:
		destroy_vod_job(&p)
	case Vod_Url_Job:
		destroy_vod_url_job(&p)
	case Vod_Chat_Job:
		destroy_vod_chat_job(&p)
	case Videos_Job:
		destroy_videos_job(&p)
	case Link_Job:
		destroy_link_job(&p)
	case Vod_Extras_Job:
		destroy_vod_extras_job(&p)
	case Emoji_Job:
		destroy_emoji_job(&p)
	case Cache_Prune_Job, Streamer_Job:
	case Notify_Job:
		destroy_notify_job(&p)
	case History_Job:
		destroy_history_job(&p)
	case Mod_Job:
		destroy_mod_job(&p)
	case Link_Preview_Job:
		destroy_link_preview_job(&p)
	case Chat_Log_Job:
		destroy_chat_log_job(&p)
	case Preview_Job:
		destroy_preview_job(&p)
	case Qualities_Job:
		destroy_qualities_job(&p)
	case Update_Check_Job:
		destroy_update_check_job(&p)
	case Update_Download_Job:
		destroy_update_download_job(&p)
	case Eventsub_Subscribe_Job:
		destroy_eventsub_subscribe_job(&p)
	case Card_Follows_Job:
		destroy_card_follows_job(&p)
	case Category_Follow_Job:
		destroy_category_follow_job(&p)
	case Ping_Job:
	case Latency_Job:
		destroy_latency_job(&p)
	case Points_Job:
		destroy_points_job(&p)
	case Screenshot_Job:
		destroy_screenshot_job(&p)
	case Bonus_Job:
		destroy_bonus_job(&p)
	case Drops_Job:
		destroy_drops_job(&p)
	case Room_Name_Job:
		destroy_room_name_job(&p)
	case Rewards_Job:
		destroy_rewards_job(&p)
	case Chat_Banner_Job:
		destroy_chat_banner_job(&p)
	case Prediction_Bet_Job:
		destroy_prediction_bet_job(&p)
	case Poll_Vote_Job:
		destroy_poll_vote_job(&p)
	case Whispers_Job:
		destroy_whispers_job(&p)
	case Whisper_Send_Job:
		destroy_whisper_send_job(&p)
	}
	free(job)
}
