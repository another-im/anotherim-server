<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim\Command;

use OC\User\PartiallyDeletedUsersBackend;
use OC\User\User;
use OCP\EventDispatcher\IEventDispatcher;
use OCP\IConfig;
use OCP\IUserManager;
use Symfony\Component\Console\Command\Command;
use Symfony\Component\Console\Input\InputArgument;
use Symfony\Component\Console\Input\InputInterface;
use Symfony\Component\Console\Output\OutputInterface;

/**
 * ctl.sh delete: somebody and their files. occ user:delete does not find
 * whose deletion broke off, since our row goes first; Nextcloud finishes
 * that once a day (CleanupDeletedUsers), and this does at once.
 */
class Delete extends Command {
	public function __construct(
		private IUserManager $users,
		private IConfig $config,
		private IEventDispatcher $events,
	) {
		parent::__construct();
	}

	protected function configure(): void {
		$this->setName('anotherim:delete')
			->setDescription('Deletes somebody and their files, also where that broke off')
			->addArgument('uid', InputArgument::REQUIRED);
	}

	protected function execute(InputInterface $input, OutputInterface $output): int {
		$uid = $input->getArgument('uid');
		$user = $this->users->get($uid);
		$rest = new PartiallyDeletedUsersBackend($this->config);
		if ($user === null && $rest->userExists($uid)) {
			$output->writeln("$uid: a deletion broke off, going on with it");
			$user = new User($uid, $rest, $this->events, $this->users, $this->config);
		}
		if ($user === null) {
			// (a first sign-in cut off in the middle leaves our notes and no person)
			$notes = $this->config->getUserKeys($uid, 'anotherim') !== [];
			$this->config->deleteAllUserValues($uid);
			$output->writeln($notes ? "$uid has no files here, and what was noted of the name is gone" : "$uid has nothing here");
			return 0;
		}
		if (!$user->delete()) {
			$output->writeln("$uid could not be deleted: Nextcloud's log says why");
			return 1;
		}
		$output->writeln("$uid is deleted, files and all");
		return 0;
	}
}
