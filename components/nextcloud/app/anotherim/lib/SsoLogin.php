<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim;

use OCP\Authentication\IAlternativeLogin;
use OCP\IURLGenerator;

/** The button on the sign-in page, beside name and password. */
class SsoLogin implements IAlternativeLogin {
	public function __construct(
		private IURLGenerator $url,
	) {
	}

	public function getLabel(): string {
		return 'Sign in with your company account';
	}

	public function getLink(): string {
		return $this->url->linkToRoute('anotherim.sso.start');
	}

	public function getClass(): string {
		return '';
	}

	public function load(): void {
	}
}
