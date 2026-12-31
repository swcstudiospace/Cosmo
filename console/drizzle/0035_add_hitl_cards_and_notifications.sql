ALTER TABLE `tasks` ADD COLUMN `waiting_kind` text;
--> statement-breakpoint
ALTER TABLE `tasks` ADD COLUMN `waiting_ref` integer;
--> statement-breakpoint
ALTER TABLE `tasks` ADD COLUMN `waiting_reason` text;
--> statement-breakpoint
CREATE TABLE `hitl_cards` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`wave_id` integer,
	`status` text DEFAULT 'open' NOT NULL,
	`source_ref` text,
	`questions` text NOT NULL,
	`ruling` text,
	`created_at` integer NOT NULL,
	`answered_at` integer,
	`answered_by` text
);
--> statement-breakpoint
CREATE TABLE `waiting_reasons` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`kind` text NOT NULL,
	`reason` text NOT NULL,
	`created_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `notifications` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`type` text NOT NULL,
	`severity` text NOT NULL,
	`title` text NOT NULL,
	`body` text NOT NULL,
	`source_entry_id` integer,
	`created_at` integer NOT NULL,
	`read_at` integer
);
