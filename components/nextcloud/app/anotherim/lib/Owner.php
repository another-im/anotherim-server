<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim;

use OCP\HintException;
use OCP\IConfig;
use OCP\IUserManager;
use OCP\Server;
use Psr\Log\LoggerInterface;

/**
 * Whether who signs in is the one whose files these are: the name of a
 * deleted account may have been given to somebody else. Kept here is
 *   account_mark  the mark in the chat account's private storage, which goes
 *                 with the account (signin/internal/xmppauth/mark.go)
 *   sso_person    with one sign-on: who the person is at the provider
 * NEXT in place of either: the next one to sign in is the one (ctl.sh same).
 * What is not kept and cannot be proven is refused, never taken for granted.
 * And what cron saw, which lets nobody in and only refuses:
 *   sso_person_first  who had the account when one sign-on came to somebody
 *                     who was here before and has not signed in since;
 *                     HANDED when the operator had given it to them, who
 *                     alone can say whether that is the same person
 *   sso_person_now    who has it now, when that is another
 */
class Owner {
	private const MARK = 'account_mark';
	private const PERSON = 'sso_person';
	private const FIRST = 'sso_person_first';
	private const NOW = 'sso_person_now';
	private const NEXT = 'next';
	private const HANDED = 'handed';

	public function __construct(
		private IConfig $config,
		private LoggerInterface $log,
	) {
	}

	private function kept(string $uid, string $what): string {
		return (string)$this->config->getUserValue($uid, 'anotherim', $what, '');
	}

	private function keep(string $uid, string $what, string $value): void {
		if ($this->kept($uid, $what) !== $value) {
			$this->config->setUserValue($uid, 'anotherim', $what, $value);
		}
	}

	private function drop(string $uid, string ...$whats): void {
		foreach ($whats as $what) {
			if ($this->kept($uid, $what) !== '') {
				$this->config->deleteUserValue($uid, 'anotherim', $what);
			}
		}
	}

	/** Who the files belong to at the provider, as far as anybody knows; '' when nobody does. */
	private function person(string $uid): string {
		return $this->kept($uid, self::PERSON) ?: $this->kept($uid, self::FIRST);
	}

	/** Cron has seen who the accounts are of, uid to [person, whether the operator gave them an account that was there]. */
	public function note(array $people): void {
		$uids = array_map(strval(...), array_keys($people));
		$of = fn (string $what): array => $this->config->getUserValueForUsers('anotherim', $what, $uids);
		[$marks, $kept, $firsts, $nows] = [$of(self::MARK), $of(self::PERSON), $of(self::FIRST), $of(self::NOW)];
		foreach ($people as $uid => [$person, $handed]) {
			$was = ($kept[$uid] ?? '') ?: ($firsts[$uid] ?? '');
			if ($was === '' && !in_array($marks[$uid] ?? '', ['', self::NEXT], true)) {
				$this->config->setUserValue((string)$uid, 'anotherim', self::FIRST, $handed ? self::HANDED : $person);
			} elseif ($was !== '' && (($nows[$uid] ?? '') ?: $was) !== $person) {
				$this->config->setUserValue((string)$uid, 'anotherim', self::NOW, $person);
			}
		}
	}

	/**
	 * Whether nobody of this name has been here. $row: the name is in our
	 * table; it goes first when somebody is deleted, and their files last.
	 */
	public function isNew(string $uid, bool $row): bool {
		if ($this->config->getUserValue($uid, 'core', 'deleted', '') === 'true') {
			$this->log->warning("$uid: the files here are being deleted, nobody signs in until that is done. "
				. 'If it broke off, run ctl.sh DOMAIN delete NAME again', ['app' => 'anotherim']);
			throw new HintException('Files of an earlier account of this name are being deleted.', 'Please try again later.');
		}
		return !$row && $this->kept($uid, self::MARK) === '' && $this->kept($uid, self::PERSON) === '';
	}

	/**
	 * Before the password is asked: whether a mark may be written where
	 * there is none of ours. $person: with one sign-on, who has the account
	 * there; null for nobody, or when nobody can say now ($away).
	 */
	public function mayMark(string $uid, bool $new, ?string $person, bool $away): bool {
		$mark = $this->kept($uid, self::MARK);
		if ($away && !$new && ($mark === '' || $this->kept($uid, self::PERSON) === self::NEXT)) {
			// came by the button alone, and it is the connector that knows them; or
			// `same`, which is for one time: when the person can be written down
			throw new HintException('The sign-in service does not answer.', 'Please try again later.');
		}
		return $new || $mark === self::NEXT
			// came by the button until now, and is that same person
			|| $mark === '' && $person !== null && hash_equals($this->kept($uid, self::PERSON), $person);
	}

	/** The password is right: refuses, or keeps what is known now. $mark: what the account has, '' for none. */
	public function byPassword(string $uid, bool $new, ?string $person, bool $handed, bool $away, string $mark, bool $mayMark): void {
		$was = $this->person($uid) ?: ($handed ? self::HANDED : '');
		$now = $away ? ($this->kept($uid, self::NOW) ?: null) : $person;
		if (!$new && ($was === self::HANDED || $now !== null && $was !== '' && $was !== self::NEXT && !hash_equals($was, $now))) {
			$this->refuse($uid);
		}
		if (!$mayMark && ($mark === '' || !hash_equals($this->kept($uid, self::MARK), $mark))) {
			$this->refuse($uid);
		}
		$this->keep($uid, self::MARK, $mark);
		if ($person !== null) {
			$this->keep($uid, self::PERSON, $person);
			$this->drop($uid, self::FIRST, self::NOW);
		} elseif ($was === self::NEXT) {
			$this->drop($uid, self::PERSON, self::FIRST, self::NOW);	// its one time is over
		}
	}

	/** One sign-on's button. $made: when its connector made the account, 0 when that was there before. */
	public function byButton(string $uid, bool $new, string $person, bool $handed, int $made): void {
		$was = $this->person($uid);
		if (!$new && $was !== self::NEXT) {
			if ($was !== '' && !hash_equals($was, $person)) {
				$this->refuse($uid);
			}
			$first = Server::get(IUserManager::class)->get($uid)?->getFirstLogin() ?? -1; // 0: never, -1: long ago
			$nothing = $first === 0 && $this->kept($uid, self::MARK) === '';
			if ($this->kept($uid, self::PERSON) === '' && !$nothing && ($made === 0 || $first < $made)) {
				if ($made === 0 && !$handed) {
					$this->log->warning("$uid is not let in by one sign-on's button before one sign-in with the password: only that shows whose the files are", ['app' => 'anotherim']);
					throw new HintException('Please sign in once with your address and password.',
						'There are files under your name from before this button. Your password shows that they are yours; from then on the button works.');
				}
				$this->refuse($uid);
			}
		}
		$this->keep($uid, self::PERSON, $person);
		$this->drop($uid, self::FIRST, self::NOW);
		if ($this->kept($uid, self::MARK) === self::NEXT) {
			$this->drop($uid, self::MARK);
		}
	}

	private function refuse(string $uid): never {
		$this->log->warning("$uid is refused: the files here are of another account of that name. Find out whose the account is now. "
			. 'The same person, whose account was made anew: ctl.sh DOMAIN same NAME. '
			. 'Somebody else: ctl.sh DOMAIN delete NAME, which deletes the files for good', ['app' => 'anotherim']);
		throw new HintException('There are files of an earlier account of this name here.',
			'Whoever runs this server can delete them for you, or give them back to you if the account was yours.');
	}
}
