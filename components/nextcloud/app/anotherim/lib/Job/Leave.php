<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim\Job;

use OCA\Anotherim\Owner;
use OCA\Anotherim\Sso;
use OCP\AppFramework\Utility\ITimeFactory;
use OCP\Authentication\Token\IProvider;
use OCP\BackgroundJob\TimedJob;
use OCP\IConfig;
use OCP\IUserManager;
use Psr\Log\LoggerInterface;

/**
 * With one sign-on: whose account was shut is shut out here too, at every
 * run of cron, with every browser and device signed out for good; and let in
 * again once it is open. Whose password is another, by a new one on the page
 * or because the account was given to somebody else, is signed out as well.
 * Whom the operator shut out (ctl.sh off) stays out.
 */
class Leave extends TimedJob {
	private const MARK = 'shut_by_sso';

	public function __construct(
		ITimeFactory $time,
		private Sso $sso,
		private Owner $owner,
		private IUserManager $users,
		private IProvider $tokens,
		private IConfig $config,
		private LoggerInterface $log,
	) {
		parent::__construct($time);
		$this->setInterval(1);	// each time cron comes round
	}

	protected function run($argument): void {
		if (!$this->sso->on() || ($people = $this->sso->people()) === null) {
			return;	// nobody can tell: nothing changes
		}
		$this->owner->note(array_map(static fn (array $one) => [$one[3], $one[4]], $people));
		foreach ($this->sso->changed($people) as $uid => [, $mark, $since]) {
			$user = $this->users->get((string)$uid);
			if ($user !== null) {
				$this->sso->keep($user, $mark, $since);
			}
		}
		$shut = array_map(strval(...), array_keys(array_filter($people, static fn (array $one) => $one[0])));
		foreach ($shut as $uid) {
			$user = $this->users->get($uid);
			if ($user !== null && $user->isEnabled()) {
				$user->setEnabled(false);
				$this->config->setUserValue($uid, 'anotherim', self::MARK, '1');
				$this->tokens->invalidateTokensOfUser($uid, null);
				$this->log->warning("$uid is shut out: the account is shut", ['app' => 'anotherim']);
			}
		}
		// only who is said to be open: a connector that has lost its people knows nobody
		$open = array_diff(array_map(strval(...), array_keys($people)), $shut);
		foreach (array_intersect($this->config->getUsersForUserValue('anotherim', self::MARK, '1'), $open) as $uid) {
			$this->config->deleteUserValue($uid, 'anotherim', self::MARK);
			$this->users->get($uid)?->setEnabled(true);
			$this->log->warning("$uid is let in again: the account is open", ['app' => 'anotherim']);
		}
	}
}
