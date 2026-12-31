CREATE TABLE `tool_status` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`tool_key` text NOT NULL,
	`display_name` text NOT NULL,
	`status` text NOT NULL,
	`detail` text DEFAULT '' NOT NULL,
	`checked_by` text DEFAULT '' NOT NULL,
	`source_check` text DEFAULT '' NOT NULL,
	`checked_at` integer NOT NULL
);
--> statement-breakpoint
CREATE UNIQUE INDEX `tool_status_tool_key_unique` ON `tool_status` (`tool_key`);
--> statement-breakpoint
CREATE TABLE `tool_refresh_requests` (
	`id` integer PRIMARY KEY NOT NULL,
	`requested_by` text DEFAULT '' NOT NULL,
	`requested_at` integer NOT NULL
);
