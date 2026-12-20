CREATE TABLE `repo_trees` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`root_label` text NOT NULL,
	`entries` text NOT NULL,
	`recorded_by` text NOT NULL,
	`source_note` text DEFAULT '' NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `repo_files` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`root_label` text NOT NULL,
	`path` text NOT NULL,
	`content` text NOT NULL,
	`truncated` integer DEFAULT false NOT NULL,
	`recorded_by` text NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE UNIQUE INDEX `repo_files_root_path_unique` ON `repo_files` (`root_label`,`path`);
--> statement-breakpoint
CREATE TABLE `terminal_requests` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`command` text NOT NULL,
	`cwd` text,
	`requested_by` text DEFAULT '' NOT NULL,
	`status` text DEFAULT 'queued' NOT NULL,
	`output` text,
	`recorded_by` text,
	`created_at` integer NOT NULL,
	`completed_at` integer
);
