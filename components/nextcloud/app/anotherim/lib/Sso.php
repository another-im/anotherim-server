<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim;

use OC\ServiceUnavailableException;
use OCP\Authentication\Token\IProvider;
use OCP\IConfig;
use OCP\IUser;
use Psr\Log\LoggerInterface;

/**
 * One sign-on's connector (components/sso), asked over a network the two
 * have for themselves. Its address and the token shown it are there with
 * SSO at make env alone.
 */
class Sso {
	private const MARK = 'sso_mark';

	public function __construct(
		private IConfig $config,
		private IProvider $tokens,
		private LoggerInterface $log,
	) {
	}

	private function setting(string $name): string {
		return (string)($this->config->getSystemValue('anotherim')[$name] ?? '');
	}

	public function on(): bool {
		return $this->setting('sso_url') !== '' && $this->setting('sso_token') !== '';
	}

	/** Where the browser goes to sign in, and comes back from with $state. */
	public function signIn(string $state, #[\SensitiveParameter] string $word): string {
		$proof = rtrim(strtr(base64_encode(hash('sha256', $word, true)), '+/', '-_'), '=');
		return $this->setting('sso_url') . '/disk?' . http_build_query(['state' => $state, 'proof' => $proof]);
	}

	/**
	 * Whose the code is: the name here, the mark and since when it is, who the person is (Owner.php)
	 * and when their account was made, whether the operator gave it to them; null when the code is not good.
	 * @throws ServiceUnavailableException when the connector cannot say
	 */
	public function redeem(string $code, #[\SensitiveParameter] string $word): ?array {
		$got = $this->ask('/redeem', ['code' => $code, 'word' => $word]);
		$name = $got['name'] ?? null;
		if (!is_string($name) || !preg_match('/^[a-z0-9._-]+$/D', $name)) {
			return null;
		}
		return [$this->uid($name), (string)$got['mark'], (int)$got['since'], $this->who($got), (int)$got['made'], (bool)($got['handed'] ?? false)];
	}

	/**
	 * Who the person with this name is at the provider, and whether the operator gave them an account that was there;
	 * nulls without one sign-on, or when it knows nobody of the name.
	 * @throws ServiceUnavailableException when the connector cannot say
	 */
	public function person(string $uid): array {
		if (!$this->on()) {
			return [null, false];
		}
		$name = (string)strstr($uid, '@', true);
		$one = ($this->ask('/people?' . http_build_query(['name' => $name]), null, 3) ?? [])[$name] ?? null;
		return $one === null ? [null, false] : [$this->who($one), (bool)($one['handed'] ?? false)];
	}

	private function who(array $one): string {
		$person = $one['person'] ?? '';
		if (!is_string($person) || !preg_match('/^[0-9a-f]{32}$/D', $person)) {
			$this->log->error("one sign-on's connector does not say who a person is: is it older than this app?", ['app' => 'anotherim']);
			throw new ServiceUnavailableException('The sign-in service does not say who you are.');
		}
		return $person;
	}

	/** Everybody with an account there, by the name here: whether it is shut, the mark, since when, who the person is, whether the operator gave it to them; null when nobody can tell. */
	public function people(): ?array {
		try {
			$people = $this->ask('/people');
		} catch (ServiceUnavailableException) {
			$people = null;
		}
		if ($people === null) {
			return null;
		}
		$all = [];
		foreach ($people as $name => $one) {
			$all[$this->uid((string)$name)] = [(bool)$one['shut'], (string)$one['mark'], (int)$one['since'], $this->who($one), (bool)($one['handed'] ?? false)];
		}
		return $all;
	}

	/** Of these, those whose mark is another than the one kept here. */
	public function changed(array $people): array {
		$kept = $this->config->getUserValueForUsers('anotherim', self::MARK, array_map(strval(...), array_keys($people)));
		return array_filter($people, static fn (array $one, $uid) => ($kept[$uid] ?? null) !== $one[1], ARRAY_FILTER_USE_BOTH);
	}

	/**
	 * Keeps the mark, which stands for the person and their password there.
	 * It is another: the password was changed, or the account given to
	 * somebody else, so every browser and device is signed out here. The
	 * first mark of somebody who came here before it was made is another too.
	 */
	public function keep(IUser $user, string $mark, int $since): void {
		$uid = $user->getUID();
		$was = $this->config->getUserValue($uid, 'anotherim', self::MARK, '');
		if ($was === $mark) {
			return;
		}
		$first = $user->getFirstLogin(); // 0: never, -1: long ago
		if ($was !== '' || $first !== 0 && $first < $since) {
			$this->tokens->invalidateTokensOfUser($uid, null);
			$this->log->warning("$uid is signed out everywhere: the password is another", ['app' => 'anotherim']);
		}
		$this->config->setUserValue($uid, 'anotherim', self::MARK, $mark);
	}

	private function uid(string $name): string {
		return $name . '@' . $this->setting('domain');
	}

	/** The answer; null for the connector's no to a code. */
	private function ask(string $path, ?array $post = null, int $seconds = 10): ?array {
		$c = curl_init('http://sso:8081' . $path);
		curl_setopt_array($c, [
			CURLOPT_HTTPHEADER => ['Authorization: Bearer ' . $this->setting('sso_token')],
			CURLOPT_RETURNTRANSFER => true,
			CURLOPT_PROXY => '',
			CURLOPT_TIMEOUT => $seconds,
		] + ($post === null ? [] : [CURLOPT_POSTFIELDS => http_build_query($post)]));
		$answer = curl_exec($c);
		$code = curl_getinfo($c, CURLINFO_RESPONSE_CODE);
		if ($code === 403 && $path === '/redeem') { // nowhere else is it an answer
			return null;
		}
		$got = $code === 200 ? json_decode((string)$answer, true) : null;
		if (!is_array($got)) {
			$this->log->warning("one sign-on's connector answered $path with " . ($code ?: curl_error($c)), ['app' => 'anotherim']);
			throw new ServiceUnavailableException('The sign-in service does not answer.');
		}
		return $got;
	}
}
