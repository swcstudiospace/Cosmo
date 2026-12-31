CREATE TABLE `search_filters` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`name` text NOT NULL,
	`query` text NOT NULL,
	`task_id` integer,
	`kind` text,
	`tool_status` text,
	`created_at` integer NOT NULL
);
