CREATE TABLE `substrate_links` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`substrate_ref` text NOT NULL,
	`note` text DEFAULT '' NOT NULL,
	`created_by` text DEFAULT '' NOT NULL,
	`created_at` integer NOT NULL
);
--> statement-breakpoint
CREATE UNIQUE INDEX `substrate_links_task_id_unique` ON `substrate_links` (`task_id`);
--> statement-breakpoint
CREATE TABLE `substrate_events` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`kind` text NOT NULL,
	`summary` text NOT NULL,
	`source_tool` text NOT NULL,
	`recorded_by` text NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `lane_snapshots` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`queue_key` text NOT NULL,
	`counts` text NOT NULL,
	`recorded_by` text NOT NULL,
	`source_note` text DEFAULT '' NOT NULL,
	`recorded_at` integer NOT NULL
);
