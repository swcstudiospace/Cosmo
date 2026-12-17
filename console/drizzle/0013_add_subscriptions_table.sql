CREATE TABLE `subscriptions` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`subscriber` text NOT NULL,
	`events` text NOT NULL,
	`created_at` integer NOT NULL
);
