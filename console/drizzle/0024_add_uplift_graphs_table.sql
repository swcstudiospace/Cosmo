CREATE TABLE `uplift_graphs` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`session_id` text NOT NULL,
	`task_id` integer,
	`phase` text NOT NULL,
	`nodes` text NOT NULL,
	`edges` text NOT NULL,
	`waves` text NOT NULL,
	`recorded_by` text NOT NULL,
	`source_note` text DEFAULT '' NOT NULL,
	`recorded_at` integer NOT NULL
);
