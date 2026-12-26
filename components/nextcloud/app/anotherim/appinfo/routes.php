<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0
// With one sign-on (SSO at make env): the way to the connector's sign-in and back.
return ['routes' => [
	['name' => 'sso#start', 'url' => '/sso/start', 'verb' => 'GET'],
	['name' => 'sso#back', 'url' => '/sso/back', 'verb' => 'GET'],
]];
