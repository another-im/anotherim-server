<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0

declare(strict_types=1);

namespace OCA\Anotherim\Dav;

use OCA\Anotherim\Board;
use OCA\Anotherim\Volume;
use OCP\IUserSession;
use Sabre\DAV\Exception\InsufficientStorage;
use Sabre\DAV\Exception\LengthRequired;
use Sabre\DAV\Exception\NotFound;
use Sabre\DAV\Server;
use Sabre\DAV\ServerPlugin;
use Sabre\HTTP\RequestInterface;

/**
 * Refuses what stores more (507) once the volume is full. All uploads of the
 * web page, the apps and WebDAV pass here; moving and deleting stay
 * possible, so that people can make room.
 *
 * And refuses an upload that does not say its size (411): Nextcloud 35.0.4
 * checks a person's quota against the size said, and without one stores the
 * file whole, past the quota (tests/nextcloud.sh, "without saying the size").
 *
 * After what changes a person's files the other programs are told how much
 * that person has here (Board).
 */
class VolumeGuard extends ServerPlugin {
	private Server $server;

	public function __construct(
		private Volume $volume,
		private Board $board,
		private IUserSession $session,
	) {
	}

	public function initialize(Server $server): void {
		$this->server = $server;
		// after the sign-in (10), before anything is written
		$server->on('beforeMethod:*', [$this, 'before'], 20);
		$server->on('afterMethod:*', [$this, 'after']);
	}

	public function before(RequestInterface $request): void {
		if ($request->getMethod() === 'PUT' && !is_numeric($request->getHeader('Content-Length'))) {
			throw new LengthRequired('An upload has to say its size (Content-Length)');
		}
		$why = in_array($request->getMethod(), ['PUT', 'POST', 'COPY'], true) ? $this->volume->full() : null;
		if ($why === null && ($size = $this->size($request)) > 0) {
			$why = $this->volume->short($size);
		}
		if ($why !== null) {
			throw new InsufficientStorage("Nothing can be stored now: $why");
		}
	}

	public function after(RequestInterface $request): void {
		$uid = $this->session->getUser()?->getUID() ?? '';
		if (str_contains($uid, '@') && in_array($request->getMethod(), ['PUT', 'POST', 'DELETE', 'MOVE', 'COPY'], true)) {
			$this->board->publish($uid);
		}
	}

	/** The bytes the request will write: what it brings, or what is copied, or joined from pieces, here. */
	private function size(RequestInterface $request): int {
		$method = $request->getMethod();
		if ($method === 'PUT' || $method === 'POST') {
			return (int)$request->getHeader('Content-Length');
		}
		if ($method !== 'COPY' && !($method === 'MOVE' && basename($request->getPath()) === '.file')) {
			return 0;
		}
		try {
			$node = $this->server->tree->getNodeForPath($request->getPath());
			return method_exists($node, 'getSize') ? (int)$node->getSize() : 0;
		} catch (NotFound) {
			return 0;
		}
	}
}
