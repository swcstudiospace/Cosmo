CREATE TABLE `templates` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`name` text NOT NULL,
	`shape` text NOT NULL,
	`wave_titles` text NOT NULL,
	`notes` text NOT NULL DEFAULT '',
	`seeded` integer DEFAULT 0 NOT NULL,
	`created_at` integer NOT NULL
);
