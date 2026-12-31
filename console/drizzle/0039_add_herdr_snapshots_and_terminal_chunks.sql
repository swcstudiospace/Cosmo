CREATE TABLE `herdr_snapshots` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`recorded_at` integer NOT NULL,
	`recorded_by` text NOT NULL,
	`health_json` text NOT NULL,
	`sessions_json` text NOT NULL
);
--> statement-breakpoint
CREATE TABLE `terminal_chunks` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`session_key` text NOT NULL,
	`seq` integer,
	`marker` text,
	`text` text NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE INDEX `terminal_chunks_session_id_idx` ON `terminal_chunks` (`session_key`, `id`);
