CREATE TABLE `view_prefs` (
	`id` integer PRIMARY KEY NOT NULL,
	`density` text DEFAULT 'dense' NOT NULL,
	`font_size` text DEFAULT 'm' NOT NULL,
	`time_mode` text DEFAULT 'absolute' NOT NULL,
	`theme` text DEFAULT 'system' NOT NULL,
	`font_stack` text DEFAULT 'system' NOT NULL,
	`sidebar_collapsed` integer DEFAULT false NOT NULL,
	`sounds` integer DEFAULT false NOT NULL,
	`updated_at` integer NOT NULL
);
