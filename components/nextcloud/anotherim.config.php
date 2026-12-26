<?php
// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0
// The deployment's settings of Nextcloud (WITH_NEXTCLOUD=yes), from the variables
// make env writes into state/<domain>/nextcloud/env. setup.sh copies this
// file into Nextcloud's config directory at every start as
// zz-anotherim.config.php, read after the image's own files there: what is
// set here wins over config.php and cannot be changed from the web page.

// The TLS proxy is on this host and comes in through the published port, so
// from this project's own networks and from no other address: only what is
// from there may say whose request it is (X-Forwarded-For). Not all private
// addresses, which would take a visitor of the LAN for a proxy.
// The inner network is among them: with Podman the port may come in there.
$net = [];
foreach (array_slice((array)@file('/proc/net/route'), 1) as $l) {
	$f = preg_split('/\s+/', $l);
	if ($f[2] === '00000000' && $f[7] !== '00000000') {
		$ip = implode('.', array_reverse(array_map('hexdec', str_split($f[1], 2))));
		$net[] = $ip . '/' . substr_count(decbin(hexdec($f[7])), '1');
	}
}

$s3 = parse_url(getenv('S3_ENDPOINT'));

$CONFIG = [
	// the name people use; TLS is the operator's proxy's
	'trusted_domains' => [getenv('NEXTCLOUD_HOST')],
	'trusted_proxies' => $net,
	'overwritehost' => getenv('NEXTCLOUD_HOST'),
	'overwriteprotocol' => 'https',
	'overwrite.cli.url' => 'https://' . getenv('NEXTCLOUD_HOST'),

	// our app beside the image's two places, read only
	'apps_paths' => [
		['path' => OC::$SERVERROOT . '/apps', 'url' => '/apps', 'writable' => false],
		['path' => OC::$SERVERROOT . '/custom_apps', 'url' => '/custom_apps', 'writable' => true],
		['path' => '/anotherim/app', 'url' => '/anotherim-app', 'writable' => false],
	],
	'anotherim' => [
		'domain' => getenv('NEXTCLOUD_XMPP_DOMAIN'),
		'files' => getenv('QUOTA_FILES'),
		'total' => getenv('NEXTCLOUD_TOTAL'),
		'keep_free' => getenv('NEXTCLOUD_KEEP_FREE'),
		// one sign-on (components/sso/compose.nextcloud.yaml); empty without it
		'sso_url' => (string)getenv('NEXTCLOUD_SSO_URL'),
		'sso_token' => (string)getenv('NEXTCLOUD_SSO_TOKEN'),
	],

	// one user of its PostgreSQL, the one make env names. Nextcloud would make
	// itself another with a password of its own, and no backup could be put
	// back into a new database
	'setup_create_db_user' => false,

	// the files: this part's bucket in the store (s3/nextcloud.env), RustFS
	// or one elsewhere. Nextcloud itself would make a bucket that is missing
	// without a word, and a lost store would look like an empty one
	'objectstore' => [
		'class' => '\\OC\\Files\\ObjectStore\\S3',
		'arguments' => [
			'hostname' => $s3['host'],
			'port' => $s3['port'] ?? ($s3['scheme'] === 'https' ? 443 : 80),
			'use_ssl' => $s3['scheme'] === 'https',
			'use_path_style' => true,
			'region' => getenv('S3_REGION'),
			'bucket' => getenv('S3_BUCKET'),
			'verify_bucket_exists' => false,
			'key' => getenv('S3_KEY'),
			'secret' => getenv('S3_SECRET'),
			'use_nextcloud_bundle' => 1,
		],
	],

	// the password is the XMPP server's: no copy of it in a session, no reset
	'auth.storeCryptedPassword' => false,
	'lost_password_link' => 'disabled',
	// Nextcloud's own count, by address. It takes each repeat of an old device's
	// one wrong password for a try, and at its 10 shuts out all behind that
	// address. Guesses at people's passwords are bounded by xmppcheck, before
	// it; this is left for links' passwords and the administrator's
	'auth.bruteforce.protection.enabled' => true,
	'auth.bruteforce.max-attempts' => 300,
	'ratelimit.protection.enabled' => true,

	// nothing asked of the world: no app store, update check, usage survey,
	// link preview, news, federation's lookup server or mobile push
	'has_internet_connection' => false,
	'appstoreenabled' => false,
	'updatechecker' => false,
	'upgrade.disable-web' => true,
	'gs.enabled' => false,
	'lookup_server' => '',
	// (a link in a text would be fetched by this server, for strangers too)
	'reference_opengraph' => false,
	'enable_previews' => true,
	'profile.enabled' => false,

	// deleted files and old versions: two weeks at most, and earlier when
	// they take more than half of what the person's quota has left
	'trashbin_retention_obligation' => 'auto, 14',
	'versions_retention_obligation' => 'auto, 14',
	// no sample files in each new home
	'skeletondirectory' => '',
	'templatedirectory' => '',
	'defaultapp' => 'files',

	'loglevel' => 2,
	'log_type' => 'errorlog',
	'maintenance_window_start' => 1,
];

// TLS_CA_BUNDLE, joined with Nextcloud's own by setup.sh
if (is_file(OC::$SERVERROOT . '/config/anotherim-ca.crt')) {
	$CONFIG['default_certificates_bundle_path'] = OC::$SERVERROOT . '/config/anotherim-ca.crt';
}
