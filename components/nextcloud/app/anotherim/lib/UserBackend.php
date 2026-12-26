<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim;

use OC\ServiceUnavailableException;
use OCP\IConfig;
use OCP\IDBConnection;
use OCP\IRequest;
use OCP\Server;
use OCP\User\Backend\ABackend;
use OCP\User\Backend\ICheckPasswordBackend;
use OCP\User\Backend\ICountUsersBackend;
use OCP\User\Backend\IGetDisplayNameBackend;
use Psr\Log\LoggerInterface;

/**
 * The accounts are the XMPP server's. A person's name here is the XMPP
 * address in lower case; the password is asked of the XMPP server through
 * xmppcheck (../../signin) and kept nowhere. What is kept is the table
 * anotherim_users: who has signed in once, since Nextcloud must know its
 * people without their password.
 */
class UserBackend extends ABackend implements ICheckPasswordBackend, IGetDisplayNameBackend, ICountUsersBackend {
	private const TABLE = 'anotherim_users';
	/** @var array<string, bool> */
	private array $known = [];

	public function __construct(
		private IDBConnection $db,
		private IConfig $config,
		private IRequest $request,
		private LoggerInterface $log,
		private Board $board,
	) {
	}

	public function getBackendName(): string {
		return 'XMPP';
	}

	/** The name of $login here; null when it can be no account of the domain. */
	private function name(string $login): ?string {
		$domain = $this->config->getSystemValue('anotherim')['domain'] ?? '';
		$name = strtolower(trim($login));
		// the characters Nextcloud takes in a name, and its longest one
		return $domain !== '' && strlen($name) <= 64
			&& preg_match('/^[a-z0-9_.\-]+@' . preg_quote($domain, '/') . '$/D', $name) ? $name : null;
	}

	public function checkPassword(string $loginName, #[\SensitiveParameter] string $password): string|false {
		$name = $this->name($loginName);
		if ($name === null && str_contains($loginName, '@')) {
			// not the name itself: it may be a password typed into the wrong field
			$this->log->warning('a sign-in with an address Nextcloud cannot take was refused: letters a to z, digits and . _ - before the @, '
				. 'this domain after it, 64 characters in all', ['app' => 'anotherim']);
		}
		if ($name === null || $password === '') {
			return false;
		}
		$owner = Server::get(Owner::class);
		$new = $owner->isNew($name, $this->userExists($name));
		[$person, $handed, $away] = [null, false, false];
		try {
			[$person, $handed] = Server::get(Sso::class)->person($name);
		} catch (ServiceUnavailableException) { // passwords go on without the connector; what cron saw last holds
			$away = true;
		}
		$mayMark = $owner->mayMark($name, $new, $person, $away);
		$mark = $this->ask($name, $password, $mayMark);
		if ($mark === null) {
			return false;
		}
		$owner->byPassword($name, $new, $person, $handed, $away, $mark, $mayMark);
		$this->remember($name);
		return $name;
	}

	private function remember(string $name): void {
		if (!$this->userExists($name)) {
			$this->db->insertIgnoreConflict(self::TABLE, ['uid' => $name]);
			$this->known[$name] = true;
			$this->board->publish($name);
		}
	}

	/** Whether Nextcloud can take this name, of somebody one sign-on's connector vouches for (Sso.php). */
	public function takes(string $uid): bool {
		return $this->name($uid) === $uid;
	}

	/** They are let in (Owner.php). */
	public function meet(string $uid): void {
		$this->remember($uid);
	}

	/**
	 * One question to xmppcheck: 200 yes, 403 no. Anything else is no answer
	 * and not a wrong password: Nextcloud would count it against the address,
	 * and shut everybody behind it out for as long as the chat server is away.
	 * Returns null for no, else the account's mark, '' when it has none.
	 */
	private function ask(string $name, #[\SensitiveParameter] string $password, bool $mayMark): ?string {
		$token = trim((string)@file_get_contents('/run/anotherim/signin-token'));
		$c = curl_init('http://xmppcheck/account' . ($mayMark ? '?make' : ''));
		curl_setopt_array($c, [
			CURLOPT_UNIX_SOCKET_PATH => '/run/anotherim/ask/socket',
			CURLOPT_POSTFIELDS => implode("\t", [$token, $name, $this->request->getRemoteAddress(), $password]),
			CURLOPT_RETURNTRANSFER => true,
			CURLOPT_TIMEOUT => 20,	// longer than its own time: 12 seconds and 4 of waiting its turn
		]);
		$answer = (string)curl_exec($c);
		$code = curl_getinfo($c, CURLINFO_RESPONSE_CODE);
		if ($code !== 403 && ($code !== 200 || !str_starts_with($answer, 'mark ') || $mayMark && $answer === 'mark ')) {
			$this->log->error($code === 0 ? 'xmppcheck did not answer: ' . curl_error($c)
				: "xmppcheck cannot tell (HTTP $code): its log has the reason", ['app' => 'anotherim']);
			throw new ServiceUnavailableException('Passwords cannot be checked at the moment, the chat server does not answer. Please try again later.');
		}
		return $code === 200 ? substr($answer, 5) : null;
	}

	public function userExists($uid): bool {
		$uid = (string)$uid;
		if (!isset($this->known[$uid])) {
			$q = $this->db->getQueryBuilder();
			$q->select('uid')->from(self::TABLE)->where($q->expr()->eq('uid', $q->createNamedParameter($uid)));
			$r = $q->executeQuery();
			$this->known[$uid] = $r->fetchOne() !== false;
			$r->closeCursor();
		}
		return $this->known[$uid];
	}

	/** Called when the administrator deletes the person here, files and all; the XMPP account is not touched. */
	public function deleteUser($uid): bool {
		$q = $this->db->getQueryBuilder();
		$q->delete(self::TABLE)->where($q->expr()->eq('uid', $q->createNamedParameter((string)$uid)));
		unset($this->known[(string)$uid]);
		$this->board->forget((string)$uid);
		return $q->executeStatement() > 0;
	}

	public function getUsers($search = '', $limit = null, $offset = null): array {
		$q = $this->db->getQueryBuilder();
		$q->select('uid')->from(self::TABLE)->orderBy('uid')->setMaxResults($limit)->setFirstResult($offset ?? 0);
		if ($search !== '') {
			$q->where($q->expr()->iLike('uid', $q->createNamedParameter('%' . $this->db->escapeLikeParameter($search) . '%')));
		}
		$r = $q->executeQuery();
		$names = $r->fetchAll(\PDO::FETCH_COLUMN);
		$r->closeCursor();
		return $names;
	}

	public function hasUserListings(): bool {
		return true;
	}

	public function countUsers(): int {
		$q = $this->db->getQueryBuilder();
		$r = $q->select($q->func()->count('*'))->from(self::TABLE)->executeQuery();
		$n = (int)$r->fetchOne();
		$r->closeCursor();
		return $n;
	}

	public function getDisplayName($uid): string {
		return (string)$uid;
	}

	public function getDisplayNames($search = '', $limit = null, $offset = null): array {
		$names = $this->getUsers($search, $limit, $offset);
		return array_combine($names, $names);
	}
}
