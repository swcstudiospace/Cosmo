CREATE TABLE `approvals` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`question` text NOT NULL,
	`options` text NOT NULL,
	`recommended_option` integer,
	`context` text DEFAULT '' NOT NULL,
	`status` text DEFAULT 'pending' NOT NULL,
	`chosen_option` text,
	`chosen_option_index` integer,
	`resolution_note` text,
	`resolution_entry_id` integer,
	`created_at` integer NOT NULL,
	`resolved_at` integer
);
