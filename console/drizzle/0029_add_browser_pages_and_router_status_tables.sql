CREATE TABLE `browser_pages` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`url` text NOT NULL,
	`title` text DEFAULT '' NOT NULL,
	`extract` text DEFAULT '' NOT NULL,
	`recorded_by` text NOT NULL,
	`recorded_at` integer NOT NULL
);
--> statement-breakpoint
CREATE TABLE `router_status` (
	`id` integer PRIMARY KEY NOT NULL,
	`payload` text NOT NULL,
	`recorded_at` integer NOT NULL
);
