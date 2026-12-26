<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim\Command;

use OCA\Anotherim\UserBackend;
use OCA\Anotherim\Volume;
use OCP\Files\IRootFolder;
use OCP\Files\NotFoundException;
use OCP\IUserManager;
use OCP\Util;
use Symfony\Component\Console\Command\Command;
use Symfony\Component\Console\Input\InputArgument;
use Symfony\Component\Console\Input\InputInterface;
use Symfony\Component\Console\Output\OutputInterface;

/** occ anotherim:usage [address]: what each person has here, as its database counts it (ctl.sh usage) */
class Usage extends Command {
	public function __construct(
		private IUserManager $users,
		private UserBackend $backend,
		private Volume $volume,
		private IRootFolder $root,
	) {
		parent::__construct();
	}

	protected function configure(): void {
		$this->setName('anotherim:usage')->setDescription('What each person stores, and all together')
			->addArgument('user', InputArgument::OPTIONAL, 'one address');
	}

	protected function execute(InputInterface $input, OutputInterface $output): int {
		$one = $input->getArgument('user');
		$line = '%-32s %10s %10s %10s %10s %10s  %s';
		$size = function (string $dir): string {
			try {
				return Util::humanFileSize($this->root->get($dir)->getSize(false));
			} catch (NotFoundException) {
				return '0 B';
			}
		};
		$output->writeln(sprintf($line, 'account', 'quota', 'files', 'trash', 'versions', 'unfinished', ''));
		foreach ($one !== null ? [$one] : $this->backend->getUsers() as $uid) {
			$user = $this->users->get($uid);
			if ($user === null) {
				$output->writeln("$uid has never signed in to Nextcloud");
				continue;
			}
			$home = "/$uid";
			$this->root->getUserFolder($uid);
			$output->writeln(sprintf($line, $uid, $user->getQuota(), $size("$home/files"), $size("$home/files_trashbin"),
				$size("$home/files_versions"), $size("$home/uploads"), $user->isEnabled() ? '' : 'off'));
		}
		if ($one === null) {
			$used = $this->volume->measure();
			$output->writeln(sprintf('all together %s of NEXTCLOUD_TOTAL %s (%d %%)%s', Util::humanFileSize($used),
				Util::humanFileSize($this->volume->limit()), intdiv(100 * $used, max(1, $this->volume->limit())),
				($why = $this->volume->full()) !== null ? "; uploads are refused: $why" : ''));
		}
		return 0;
	}
}
