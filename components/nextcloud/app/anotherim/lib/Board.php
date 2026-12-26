<?php

// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim;

use OCP\DB\QueryBuilder\IQueryBuilder;
use OCP\EventDispatcher\Event;
use OCP\EventDispatcher\IEventListener;
use OCP\IConfig;
use OCP\IDBConnection;
use OCP\User\GetQuotaEvent;
use Psr\Log\LoggerInterface;

/**
 * One limit on a person's files over several programs (docs/accounts.md, "The
 * quotas"). Each publishes how many bytes it has of a person, a small entry each,
 * and each refuses by the same sum:
 *
 *   room = the person's limit - what the others published - what one has itself
 *
 *   /board/limit/<name>         the person's own limit in bytes, or `none`; no
 *                               file: QUOTA_FILES. The chat server's
 *   /board/used/cloud/<name>    ours: the files a person owns here, without
 *                               trash and old versions
 *   /board/used/<other>/<name>  another program's (chat: files sent in chats)
 *
 * <name> is the address, its bytes in small hex digits. Ours alone is mounted to
 * be written. An entry is a symbolic link whose target is the number, at most 16
 * digits. Nobody follows it: reading where a link leads opens nothing, so that
 * no program can make another wait or read without end. Anything else is not
 * known, and counts nothing.
 *
 * Nextcloud asks for a person's quota by GetQuotaEvent, at each request, and takes
 * off itself what the person has here: so it is told the limit less the others'.
 *
 * @template-implements IEventListener<GetQuotaEvent>
 */
class Board implements IEventListener {
	private const DIR = '/board';
	private const OURS = self::DIR . '/used/cloud';
	/** a home's files, as Nextcloud's own quota counts them */
	private const FILES = 'files';
	private const DAY = 86400;

	public function __construct(
		private IConfig $config,
		private IDBConnection $db,
		private LoggerInterface $log,
	) {
	}

	public function handle(Event $event): void {
		// `admin` is no account of the chat server
		if ($event instanceof GetQuotaEvent && str_contains($uid = $event->getUser()->getUID(), '@')) {
			$event->setQuota($this->room($uid));
		}
	}

	/** What the person may have here, in Nextcloud's words. A zero has its unit: "0" would be taken for no answer. */
	public function room(string $uid): string {
		$limit = $this->read(self::DIR . '/limit/' . self::name($uid), true)
			?? self::number((string)($this->config->getSystemValue('anotherim')['files'] ?? ''), true) ?? 'none';
		return $limit === 'none' ? 'none' : max(0, $limit - array_sum($this->others($uid))) . ' B';
	}

	/** @return array<string, int> what the other programs have of the person's */
	public function others(string $uid): array {
		$all = [];
		foreach ($this->programs() as $program) {
			$all[$program] = $this->read(self::DIR . "/used/$program/" . self::name($uid)) ?? 0;
		}
		return $all;
	}

	/** Tells the others what the person has here now. */
	public function publish(string $uid): void {
		$this->write(self::name($uid), $this->used([$uid])[$uid] ?? 0);
	}

	/** The person is no longer here, nor any file of theirs. */
	public function forget(string $uid): void {
		@unlink(self::OURS . '/' . self::name($uid));
	}

	/**
	 * All of them put right, at each run of cron: others write into folders a
	 * person shares, and a lost or wrong number must not last.
	 * @param string[] $uids
	 */
	public function round(array $uids): void {
		$here = [];
		foreach (array_chunk($uids, 500) as $some) {
			$used = $this->used($some);
			foreach ($some as $uid) {
				$here[$name = self::name($uid)] = true;
				$this->write($name, $used[$uid] ?? 0);
			}
		}
		foreach (@scandir(self::OURS) ?: [] as $name) {
			if (preg_match('/^([0-9a-f]{2})+$/D', $name) && !isset($here[$name])) {
				@unlink(self::OURS . "/$name");
			}
		}
		@touch(self::OURS . '/round');
		$this->silent();
	}

	/** The programs whose last round is a day ago: each is said once. */
	private function silent(): void {
		$before = explode(' ', $this->config->getAppValue('anotherim', 'silent'));
		$silent = [];
		foreach ($this->programs() as $program) {
			$dir = self::DIR . "/used/$program";
			clearstatcache();
			if (time() - (@filemtime("$dir/round") ?: filemtime($dir)) > self::DAY) {
				$silent[] = $program;
				if (!in_array($program, $before, true)) {
					$this->log->warning("$program has not counted its files for a day: the room people have here is by its last numbers", ['app' => 'anotherim']);
				}
			}
		}
		if ($silent !== array_values(array_filter($before))) {
			$this->config->setAppValue('anotherim', 'silent', implode(' ', $silent));
		}
	}

	/**
	 * @param string[] $uids at most 500
	 * @return array<string, int> bytes by person, as the database has them; who has no home yet is not in it
	 */
	private function used(array $uids): array {
		$homes = [];
		foreach ($uids as $uid) {
			// a storage's longer name is kept as its md5 (OC\Files\Cache\Storage::adjustStorageId)
			$id = "object::user:$uid";
			$homes[strlen($id) > 64 ? md5($id) : $id] = $uid;
		}
		$q = $this->db->getQueryBuilder();
		$q->select('s.id', 'f.size')->from('storages', 's')
			->join('s', 'filecache', 'f', $q->expr()->eq('f.storage', 's.numeric_id'))
			->where($q->expr()->in('s.id', $q->createNamedParameter(array_map(strval(...), array_keys($homes)), IQueryBuilder::PARAM_STR_ARRAY)))
			->andWhere($q->expr()->eq('f.path_hash', $q->createNamedParameter(md5(self::FILES))));
		$r = $q->executeQuery();
		$used = [];
		while ($row = $r->fetch()) {
			$used[$homes[$row['id']]] = max(0, (int)$row['size']);
		}
		$r->closeCursor();
		return $used;
	}

	/** @return string[] */
	private function programs(): array {
		return array_values(array_filter(@scandir(self::DIR . '/used') ?: [],
			static fn (string $p) => $p !== 'cloud' && preg_match('/^[a-z]+$/D', $p)));
	}

	public static function name(string $uid): string {
		return bin2hex($uid);
	}

	/** What a program wrote; null: nothing, or what is not known. */
	private function read(string $file, bool $limit = false): int|string|null {
		return self::number((string)@readlink($file), $limit);
	}

	/** 1 to 16 digits, to 2^53; for a limit `none` too. */
	public static function number(string $text, bool $limit = false): int|string|null {
		if ($limit && $text === 'none') {
			return 'none';
		}
		return preg_match('/^[0-9]{1,16}$/D', $text) && (int)$text <= 2 ** 53 ? (int)$text : null;
	}

	/** Whole or not at all, and only what changes. */
	private function write(string $name, int $bytes): void {
		$file = self::OURS . "/$name";
		if ($this->read($file) === $bytes) {
			return;
		}
		$new = self::OURS . "/.$name." . getmypid();
		@unlink($new);
		if (!@symlink((string)$bytes, $new) || !@rename($new, $file)) {
			@unlink($new);
			$this->log->error("Cannot write $file, for the other programs that keep people's files", ['app' => 'anotherim']);
		}
	}
}
