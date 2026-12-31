CREATE TABLE `ci_snapshots` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`repo` text NOT NULL,
	`pr_number` integer,
	`run_id` text NOT NULL,
	`workflow_name` text NOT NULL,
	`status` text NOT NULL,
	`conclusion` text,
	`head_sha` text DEFAULT '' NOT NULL,
	`jobs` text NOT NULL,
	`checks_summary` text NOT NULL,
	`driver_verdict` text,
	`driver_note` text,
	`task_id` integer,
	`recorded_by` text NOT NULL,
	`source_note` text DEFAULT '' NOT NULL,
	`recorded_at` integer NOT NULL
);
