CREATE TABLE `bendsql_results` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`query_text` text NOT NULL,
	`columns` text NOT NULL,
	`rows` text NOT NULL,
	`recorded_by` text NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `notification_prefs` (
	`id` integer PRIMARY KEY NOT NULL,
	`notify_on_block` integer DEFAULT false NOT NULL,
	`notify_on_wave_landed` integer DEFAULT false NOT NULL,
	`notify_on_approval` integer DEFAULT false NOT NULL,
	`updated_at` integer NOT NULL
);
