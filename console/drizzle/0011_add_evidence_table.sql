CREATE TABLE `evidence` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`entry_id` integer NOT NULL,
	`task_id` integer NOT NULL,
	`kind` text NOT NULL,
	`label` text NOT NULL,
	`url` text,
	`text_value` text,
	`created_at` integer NOT NULL
);
