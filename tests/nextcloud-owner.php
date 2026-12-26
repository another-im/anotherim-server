<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0
//
// Whose files they are (components/nextcloud/app/anotherim/lib/Owner.php, Sso.php and Job/Leave.php), with stand-ins
// for Nextcloud's classes: what a run of the containers reaches only with one sign-on and by waiting for cron.
//   php tests/nextcloud-owner.php LIB      LIB is the app's lib/; tests/nextcloud.sh runs it in Nextcloud's container

namespace OCP {
	class HintException extends \Exception {
		public function __construct(string $m, private string $hint = '') { parent::__construct($m); }
		public function getHint() { return $this->hint; }
	}
	interface IUser {}
	interface IUserManager {}
	class IConfig {
		public array $v = [];
		public function getUserValue($u, $a, $k, $d = '') { return $this->v[$a][$k][$u] ?? $d; }
		public function setUserValue($u, $a, $k, $x) { $this->v[$a][$k][$u] = $x; }
		public function deleteUserValue($u, $a, $k) { unset($this->v[$a][$k][$u]); }
		public function getUserValueForUsers($a, $k, $us) { return array_intersect_key($this->v[$a][$k] ?? [], array_flip($us)); }
		public function getUsersForUserValue($a, $k, $x) { return array_keys($this->v[$a][$k] ?? [], $x, true); }
	}
	class Server {
		public static array $has = [];
		public static function get($c) { return self::$has[$c]; }
	}
}
namespace OCP\AppFramework\Utility { interface ITimeFactory {} }
namespace OCP\Authentication\Token { class IProvider { public function invalidateTokensOfUser($u, $x) {} } }
namespace OCP\BackgroundJob { class TimedJob { public function __construct($t) {} public function setInterval($i) {} } }
namespace Psr\Log {
	class LoggerInterface { public string $said = ''; public function warning($m, $c = []) { $this->said .= $m . "\n"; } public function error($m, $c = []) { $this->said .= $m . "\n"; } }
}
namespace {
	use OCA\Anotherim\Owner;
	use OCP\HintException;
	use OCP\IConfig;
	use Psr\Log\LoggerInterface;

	class Person implements \OCP\IUser {
		public bool $enabled = true;
		public function __construct(public int $first = -1) {}
		public function getFirstLogin() { return $this->first; }
		public function isEnabled() { return $this->enabled; }
		public function setEnabled($e) { $this->enabled = $e; }
	}
	class People implements \OCP\IUserManager {
		public array $all = [];
		public function get($u) { return $this->all[$u] ?? null; }
	}
	require $argv[1] . '/Owner.php';
	const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
	const B = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
	const OLD = 'There are files of an earlier account of this name here.';
	const LATER = 'The sign-in service does not answer.';
	const BUSY = 'Files of an earlier account of this name are being deleted.';
	const ONCE = 'Please sign in once with your address and password.';

	$fail = 0;
	$config = $log = $owner = $people = null;
	/** What is kept of ann: mark, person, first login; no mark and no person is somebody without a row. */
	function kept(string $mark = '', string $person = '', int $first = 100): void {
		global $config, $log, $owner, $people;
		[$config, $log, $people] = [new IConfig(), new LoggerInterface(), new People()];
		$owner = new Owner($config, $log);
		\OCP\Server::$has[\OCP\IUserManager::class] = $people;
		if ($mark !== '' || $person !== '') {
			$people->all['ann'] = new Person($first);
		}
		if ($mark !== '') $config->setUserValue('ann', 'anotherim', 'account_mark', $mark);
		if ($person !== '') $config->setUserValue('ann', 'anotherim', 'sso_person', $person);
	}
	/** One sign-in by password: $has is the mark the chat account has; '' or what was refused with. */
	function password(string $has, ?string $person = null, bool $away = false, bool $handed = false): string {
		global $owner, $people;
		try {
			$new = $owner->isNew('ann', isset($people->all['ann']));
			$may = $owner->mayMark('ann', $new, $person, $away);
			$owner->byPassword('ann', $new, $person, $handed, $away, $has === '' && $may ? 'MADE' : $has, $may);
			$people->all['ann'] ??= new Person(100);
			return '';
		} catch (HintException $e) {
			return $e->getMessage();
		}
	}
	function button(string $person, int $made = 0, bool $handed = false): string {
		global $owner, $people;
		try {
			$owner->byButton('ann', $owner->isNew('ann', isset($people->all['ann'])), $person, $handed, $made);
			$people->all['ann'] ??= new Person(100);
			return '';
		} catch (HintException $e) {
			return $e->getMessage();
		}
	}
	function check(string $what, string $got, string $want): void {
		global $fail;
		if ($got === $want) {
			echo "ok    $what\n";
		} else {
			echo "FAIL  $what: '$got', not '$want'\n";
			$fail = 1;
		}
	}

	kept(); check('new: let in, and a mark is made', password(''), '');
	check('  the same mark: let in', password('MADE'), '');
	check('  another mark: refused', password('OTHER'), OLD);
	check('  none: refused', password(''), OLD);
	check('  the log asks whose the account is before it speaks of deleting', (string)(strpos($log->said, 'Find out whose') < strpos($log->said, 'delete NAME')), '1');
	kept('next', 'next'); check('same: let in once', password('NEW'), '');
	check('  and nobody after', password('OTHER'), OLD);
	kept('next', 'next'); check('same, and the connector is away: later', password('NEW', null, true), LATER);
	check('  it is back: let in, an old account given by the operator too', password('NEW', A, false, true), '');
	check('  and stays so', password('NEW', A, false, true), '');
	check('  nobody else, by the button', button(B, 5000), OLD);

	kept('ANN', A); check('the account linked to somebody else, by password: refused', password('ANN', B), OLD);
	check('  by the button: refused', button(B), OLD);
	kept('ANN'); $owner->note(['ann' => [A, false]]);
	check('here before one sign-on, seen by cron, then linked to somebody else: refused by password', password('ANN', B), OLD);
	check('  by the button', button(B, 5000), OLD);
	$owner->note(['ann' => [B, false]]);
	check('  with the connector away', password('ANN', null, true), OLD);
	check('  ann herself, by password: let in', password('ANN', A), '');
	check('  and then by the button', button(A), '');
	kept('ANN'); $owner->note(['ann' => [B, false]]);
	check('whom cron saw first is not let in for that: no mark', password('', B), OLD);
	check('  nor by the button', button(B), ONCE);
	kept('', A); $owner->note(['ann' => [B, false]]); $owner->note(['ann' => [A, false]]);
	check('given back after cron saw another: let in', button(A), '');

	kept('ANN'); check('an old account the operator linked to somebody: refused by password', password('ANN', B, false, true), OLD);
	check('  by the button', button(B, 0, true), OLD);
	$owner->note(['ann' => [B, true]]);
	check('  with the connector away, after cron', password('ANN', null, true), OLD);
	check('  and after cron as before it', password('ANN', B, false, true), OLD);
	$config->setUserValue('ann', 'anotherim', 'account_mark', 'next'); $config->setUserValue('ann', 'anotherim', 'sso_person', 'next');
	check('  ctl.sh same: let in by the button', button(B, 0, true), '');
	check('  and by password from then on', password('NEW', B, false, true), '');
	kept('ANN'); $owner->note(['ann' => [A, false]]);
	check('linked by the operator to whom cron saw there before: let in', password('ANN', A, false, true), '');
	kept(); check('new, and linked by the operator: let in', password('', B, false, true), '');

	kept('', A); check('the button alone until now, the connector away: later, and no word of files', password('', null, true), LATER);
	check('  nothing in the log of deleting', (string)str_contains($log->said, 'delete'), '');
	check('  the connector is back: let in, and a mark is made', password('', A), '');
	kept('ANN', A); check('the connector away, the mark is right: let in', password('ANN', null, true), '');

	kept('ANN', A); unset($people->all['ann']); $config->setUserValue('ann', 'core', 'deleted', 'true');
	check('while the files are being deleted, or that broke off: nobody by password', password('', B), BUSY);
	check('  nor by the button', button(B, 5000), BUSY);
	kept('ANN'); unset($people->all['ann']);
	check('no row and yet a mark is kept: not new', password(''), OLD);

	kept('', '', 0); $people->all['ann'] = new Person(0);
	check('a row and nothing else, never signed in: the button lets in', button(A), '');
	kept('ANN', '', 100); check('files from before the connector made the account: refused', button(B, 5000), OLD);
	kept('ANN', '', 100); check('files from before, the account linked: once by password', button(A), ONCE);

	// cron's job
	eval('namespace OCA\Anotherim; class Sso { public ?array $say; public function on() { return true; } public function people() { return $this->say; }
		public function changed($p) { return []; } }');
	require $argv[1] . '/Job/Leave.php';
	$job = function (?array $say) {
		global $owner, $people, $config, $log;
		$sso = new \OCA\Anotherim\Sso();
		$sso->say = $say;
		$time = new class implements \OCP\AppFramework\Utility\ITimeFactory {};
		$all = ['sso' => $sso, 'owner' => $owner, 'users' => $people, 'tokens' => new \OCP\Authentication\Token\IProvider(), 'config' => $config, 'log' => $log, 'time' => $time];
		$j = new \OCA\Anotherim\Job\Leave(...$all);
		(new \ReflectionMethod($j, 'run'))->invoke($j, null);
	};
	$shut = function (): string {
		global $people;
		return $people->all['ann']->enabled ? 'open' : 'shut';
	};
	kept('ANN', A); $job(['ann' => [true, 'm', 1, A, false]]); check('cron: shut there, shut here', $shut(), 'shut');
	$job([]); check('  a connector that knows nobody opens nobody', $shut(), 'shut');
	$job(null); check('  nor one that is away', $shut(), 'shut');
	$job(['bob' => [false, 'm', 1, B, false]]); check('  nor one that does not name her', $shut(), 'shut');
	$job(['ann' => [false, 'm', 1, A, false]]); check('  open there, open here', $shut(), 'open');
	exit($fail);
}
