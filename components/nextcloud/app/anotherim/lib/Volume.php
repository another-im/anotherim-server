<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim;

use OC\Files\ObjectStore\S3;
use OCP\IAppConfig;
use OCP\IConfig;
use OCP\Util;

/**
 * The bound on everything together: files, trash, old versions, uploads
 * that are not finished, previews. All of them are objects in the store, and
 * their sizes are summed by cron every five minutes (Job\Measure). What is
 * free on the disk is asked each time, of the data directory: a volume
 * beside the store's, on the same disk.
 */
class Volume {
	/** in APCu, with the process's number: how much the request it serves is bringing */
	private const COMING = 'anotherim_coming_';

	public function __construct(
		private IConfig $config,
		private IAppConfig $app,
	) {
	}

	private function size(string $key): int {
		return (int)Util::computerFileSize((string)($this->config->getSystemValue('anotherim')[$key] ?? '0'));
	}

	public function dir(): string {
		return (string)$this->config->getSystemValue('datadirectory');
	}

	public function limit(): int {
		return $this->size('total');
	}

	public function used(): int {
		return $this->app->getValueInt('anotherim', 'used');
	}

	/** Asks the store, not the database: what the database has forgotten takes room too. */
	public function measure(): int {
		$store = new S3($this->config->getSystemValue('objectstore')['arguments']);
		$used = 0;
		foreach ($store->listObjects() as $object) {
			$used += $object['metadata']['size'];
		}
		$this->app->setValueInt('anotherim', 'used', $used);
		return $used;
	}

	/** Why nothing more may be stored now; null when it may. */
	public function full(): ?string {
		if ($this->used() >= $this->limit()) {
			return 'the files of all together have reached NEXTCLOUD_TOTAL';
		}
		return $this->short(0);
	}

	/**
	 * Why these bytes may not come: the disk would have less than
	 * NEXTCLOUD_KEEP_FREE left, and the chat server's database may be on it.
	 * What the other requests are writing at this moment is counted with
	 * them. Each counts twice, since Nextcloud keeps what it receives in a
	 * temporary file while it passes it on to the store. A request says its
	 * size first and looks then, so of two at once neither overlooks the other.
	 */
	public function short(int $bytes): ?string {
		if (!apcu_enabled()) {	// occ: nobody uploads there
			return $this->left($bytes);
		}
		$coming = 0;
		if ($bytes > 0) {
			apcu_store(self::COMING . getmypid(), $bytes);
			register_shutdown_function(static fn () => apcu_delete(self::COMING . getmypid()));
		}
		foreach (new \APCUIterator('/^' . self::COMING . '/') as $key => $entry) {
			// a process that was killed takes its entry with it here
			if (is_dir('/proc/' . substr($key, strlen(self::COMING)))) {
				$coming += $entry['value'];
			} else {
				apcu_delete($key);
			}
		}
		return $this->left($coming);
	}

	private function left(int $coming): ?string {
		$free = disk_free_space($this->dir());
		if ($free !== false && $free - 2 * $coming < $this->size('keep_free')) {
			return 'the disk would have less than NEXTCLOUD_KEEP_FREE left';
		}
		return null;
	}
}
