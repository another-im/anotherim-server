<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim\AppInfo;

use OCA\Anotherim\Board;
use OCA\Anotherim\Dav\VolumeGuard;
use OCA\Anotherim\SsoLogin;
use OCA\Anotherim\UserBackend;
use OCA\DAV\Events\SabrePluginAddEvent;
use OCP\AppFramework\App;
use OCP\AppFramework\Bootstrap\IBootContext;
use OCP\AppFramework\Bootstrap\IBootstrap;
use OCP\AppFramework\Bootstrap\IRegistrationContext;
use OCP\EventDispatcher\IEventDispatcher;
use OCP\IUserManager;
use OCP\User\GetQuotaEvent;

class Application extends App implements IBootstrap {
	public const ID = 'anotherim';

	public function __construct() {
		parent::__construct(self::ID);
	}

	public function register(IRegistrationContext $context): void {
		// (for WebDAV too as long as the app is of a type remote.php loads: info.xml)
		$context->registerEventListener(GetQuotaEvent::class, Board::class);
		// the log leaves their arguments out of a trace
		$context->registerSensitiveMethods(UserBackend::class, ['checkPassword', 'ask']);
		if (getenv('NEXTCLOUD_SSO_URL')) {	// SSO at make env
			$context->registerAlternativeLogin(SsoLogin::class);
		}
	}

	public function boot(IBootContext $context): void {
		$c = $context->getServerContainer();
		$c->get(IUserManager::class)->registerBackend($c->get(UserBackend::class));
		$c->get(IEventDispatcher::class)->addListener(SabrePluginAddEvent::class,
			fn (SabrePluginAddEvent $e) => $e->getServer()->addPlugin($c->get(VolumeGuard::class)));
	}
}
