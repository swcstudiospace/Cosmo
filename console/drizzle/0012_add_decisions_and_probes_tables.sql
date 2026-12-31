CREATE TABLE `decisions` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer,
	`ruling` text NOT NULL,
	`context` text DEFAULT '' NOT NULL,
	`decided_by` text NOT NULL,
	`source_entry_id` integer,
	`created_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `probes` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`checks` text NOT NULL,
	`summary` text NOT NULL,
	`passed_count` integer NOT NULL,
	`total_count` integer NOT NULL,
	`health` text NOT NULL,
	`created_at` integer NOT NULL
);
