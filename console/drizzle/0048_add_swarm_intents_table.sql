CREATE TABLE `swarm_intents` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`kind` text NOT NULL,
	`correlation_id` text NOT NULL,
	`task_id` text NOT NULL,
	`gate` text,
	`per_target_findings` text,
	`timeout_s` integer,
	`requester` text NOT NULL,
	`status` text DEFAULT 'pending' NOT NULL,
	`recorded_at` integer NOT NULL,
	`result_summary` text,
	`result_detail` text,
	`result_recorded_by` text,
	`result_recorded_at` integer
);
