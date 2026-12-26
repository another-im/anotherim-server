<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim\Job;

use OCA\Anotherim\Board;
use OCA\Anotherim\UserBackend;
use OCA\Anotherim\Volume;
use OCP\AppFramework\Utility\ITimeFactory;
use OCP\BackgroundJob\TimedJob;
use Psr\Log\LoggerInterface;

/** At every run of cron: what each person has, for the other programs, and the volume, with a warning from 80 % on. */
class Measure extends TimedJob {
	public function __construct(
		ITimeFactory $time,
		private Volume $volume,
		private Board $board,
		private UserBackend $people,
		private LoggerInterface $log,
	) {
		parent::__construct($time);
		$this->setInterval(1);	// each time cron comes round
	}

	protected function run($argument): void {
		$this->board->round($this->people->getUsers());
		$used = $this->volume->measure();
		$percent = intdiv(100 * $used, max(1, $this->volume->limit()));
		if (($why = $this->volume->full()) !== null) {
			$this->log->error("uploads are refused: $why ($percent % of NEXTCLOUD_TOTAL used)", ['app' => 'anotherim']);
		} elseif ($percent >= 80) {
			$this->log->warning("$percent % of NEXTCLOUD_TOTAL is used; at 100 % uploads are refused", ['app' => 'anotherim']);
		}
	}
}
