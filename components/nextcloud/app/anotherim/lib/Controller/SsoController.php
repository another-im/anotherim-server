<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim\Controller;

use OC\ServiceUnavailableException;
use OC\User\LoginException;
use OC\User\Session;
use OCA\Anotherim\Owner;
use OCA\Anotherim\Sso;
use OCA\Anotherim\UserBackend;
use OCP\AppFramework\Controller;
use OCP\AppFramework\Http\Attribute\BruteForceProtection;
use OCP\AppFramework\Http\Attribute\NoCSRFRequired;
use OCP\AppFramework\Http\Attribute\PublicPage;
use OCP\AppFramework\Http\Attribute\UseSession;
use OCP\AppFramework\Http\RedirectResponse;
use OCP\AppFramework\Http\Response;
use OCP\AppFramework\Http\TemplateResponse;
use OCP\HintException;
use OCP\IRequest;
use OCP\ISession;
use OCP\IURLGenerator;
use OCP\IUserManager;
use OCP\IUserSession;
use Psr\Log\LoggerInterface;

/**
 * The browser's sign-in by the company's provider, through one sign-on's
 * connector: it knows whose account the person has. What is under way is in
 * the browser's session: a state, and a word whose hash alone leaves it.
 */
class SsoController extends Controller {
	private const KEY = 'anotherim.sso';

	public function __construct(
		string $appName,
		IRequest $request,
		private ISession $session,
		private IUserSession $users,
		private IUserManager $accounts,
		private IURLGenerator $url,
		private UserBackend $backend,
		private Sso $sso,
		private Owner $owner,
		private LoggerInterface $log,
	) {
		parent::__construct($appName, $request);
	}

	#[PublicPage]
	#[NoCSRFRequired]
	#[UseSession]
	public function start(): Response {
		if (!$this->sso->on()) {
			return $this->refuse(404, 'There is no such sign-in here.');
		}
		$state = bin2hex(random_bytes(20));
		$word = bin2hex(random_bytes(32));
		$this->session->set(self::KEY, json_encode([$state, $word, time() + 900]));
		return new RedirectResponse($this->sso->signIn($state, $word));
	}

	#[PublicPage]
	#[NoCSRFRequired]
	#[UseSession]
	#[BruteForceProtection(action: 'anotherimSso')]
	public function back(string $state = '', string $code = ''): Response {
		[$ours, $word, $until] = json_decode((string)$this->session->get(self::KEY), true) ?? ['', '', 0];
		$this->session->remove(self::KEY);
		if (!$this->sso->on() || $ours === '' || $until < time() || !hash_equals($ours, $state)) {
			return $this->refuse(403, 'This sign-in took too long, or was not begun in this browser. Please sign in again.');
		}
		try {
			$who = $this->sso->redeem($code, $word);
		} catch (ServiceUnavailableException) { // no wrong try of anybody's
			return $this->refuse(503, 'Signing in does not work now. Please try again in a few minutes.');
		}
		if ($who === null) {
			$r = $this->refuse(403, 'The sign-in was not confirmed. Please sign in again.');
			$r->throttle();
			return $r;
		}
		[$uid, $mark, $since, $person, $made, $handed] = $who;
		if (!$this->backend->takes($uid)) {
			return $this->refuse(403, 'Your address cannot be used here: it is too long.');
		}
		try {
			$this->owner->byButton($uid, $this->owner->isNew($uid, $this->backend->userExists($uid)), $person, $handed, $made);
		} catch (HintException $e) { // files of somebody who had the name before, or nobody can say
			return $this->refuse(403, $e->getMessage(), $e->getHint());
		}
		$this->backend->meet($uid);
		$user = $this->accounts->get($uid);
		if ($user === null || !$this->users instanceof Session) {
			$this->log->error("one sign-on: $uid cannot be signed in", ['app' => 'anotherim']);
			return $this->refuse(500, 'Signing in does not work now.');
		}
		$this->sso->keep($user, $mark, $since); // before this sign-in, which is good
		try {
			$this->users->completeLogin($user, ['loginName' => $uid, 'password' => '']);
		} catch (LoginException) { // shut: by the provider or by the operator
			return $this->refuse(403, 'Your account is closed.');
		}
		$this->users->createSessionToken($this->request, $uid, $uid);
		return new RedirectResponse($this->url->linkToDefaultPageUrl());
	}

	private function refuse(int $code, string $why, string $hint = ''): TemplateResponse {
		$r = new TemplateResponse('core', 'error', ['errors' => [['error' => $why, 'hint' => $hint]]], TemplateResponse::RENDER_AS_ERROR);
		$r->setStatus($code);
		return $r;
	}
}
