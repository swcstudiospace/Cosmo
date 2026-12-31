CREATE TABLE `anchor_attempts` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`task_id` integer NOT NULL,
	`chain_head` text NOT NULL,
	`genesis_digest` text NOT NULL,
	`network` text DEFAULT 'devnet' NOT NULL,
	`state` text NOT NULL,
	`tx_signature` text,
	`detail` text DEFAULT '' NOT NULL,
	`recorded_by` text NOT NULL,
	`created_at` integer NOT NULL
);
