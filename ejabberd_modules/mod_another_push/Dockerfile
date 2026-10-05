# syntax=docker/dockerfile:1
# Build ejabberd-mod-another-push for one exact ProcessOne ejabberd package: the
# beams are compiled with that release's own erl and headers, and the package
# depends on exactly that ejabberd version.
#
#   make deb EJABBERD_VERSION=26.09-1 MOD_ANOTHER_PUSH_VERSION=0.6.2
#
# ProcessOne's apt repository keeps only its newest ejabberd (26.09-1 on
# 2026-10-01), so an older one cannot be installed from it by version. The
# package comes from the release on GitHub instead, checked against
# EJABBERD_DEB_SHA256 and unpacked without its maintainer scripts: only the
# release tree is needed to compile against. The default checksum is
# 26.09-1's; another version
# needs its own.
# eunit for the tests: the release ships none; pure Erlang, OTP 28 like the release's
FROM docker.io/library/erlang:28-slim AS otp

FROM debian:bookworm-slim AS package

ARG EJABBERD_VERSION=26.09-1
ARG EJABBERD_DEB_SHA256=cff7b46d7a614f4c345c1cd7230b1d355a7c3e1f0062e6fbb514038177e4049c
ARG MOD_ANOTHER_PUSH_VERSION=0.6.2

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl; \
    rm -rf /var/lib/apt/lists/*; \
    arch="$(dpkg --print-architecture)"; \
    curl --fail --silent --show-error --location -o /tmp/ejabberd.deb \
      "https://github.com/processone/ejabberd/releases/download/${EJABBERD_VERSION%-*}/ejabberd_${EJABBERD_VERSION}_${arch}.deb"; \
    echo "${EJABBERD_DEB_SHA256}  /tmp/ejabberd.deb" | sha256sum -c -; \
    test "$(dpkg-deb -f /tmp/ejabberd.deb Package)" = ejabberd; \
    test "$(dpkg-deb -f /tmp/ejabberd.deb Version)" = "$EJABBERD_VERSION"; \
    dpkg-deb -x /tmp/ejabberd.deb /tmp/ej; \
    cp -a /tmp/ej/opt/. /opt/; \
    rm -rf /tmp/ej /tmp/ejabberd.deb

WORKDIR /build
COPY --from=otp /usr/local/lib/erlang/lib/ /tmp/otp-lib/
RUN mv "$(ls -d /tmp/otp-lib/eunit-* | head -1)" /build/eunit && rm -rf /tmp/otp-lib
COPY . .

RUN set -eux; \
    ejabberd_root="$(find /opt -mindepth 1 -maxdepth 1 -type d -name 'ejabberd-*' -print -quit)"; \
    ejabberd_ebin="$(find "$ejabberd_root/lib" -mindepth 1 -maxdepth 1 -type d -name 'ejabberd-*' -print -quit)/ebin"; \
    ejabberd_include="$(dirname "$ejabberd_ebin")/include"; \
    erl="$(find "$ejabberd_root" -path '*/bin/erl' -type f -print -quit)"; \
    clean_boot_file="$(find "$ejabberd_root/releases" -name start_clean.boot -type f -print -quit)"; \
    clean_boot="${clean_boot_file%.boot}"; \
    test -d "$ejabberd_ebin" -a -d "$ejabberd_include" -a -n "$erl" -a -n "$clean_boot_file"; \
    mkdir -p ebin; \
    (cd "$ejabberd_root/bin"; "$erl" -boot "$clean_boot" -boot_var RELEASE_LIB ../lib -noshell -pa "$ejabberd_root/lib"/*/ebin \
      -eval 'Sources = ["/build/src/mod_another_push_crypto.erl", "/build/src/mod_another_push.erl", "/build/src/mod_another_push_opt.erl", "/build/src/mod_another_push_mnesia.erl", "/build/src/mod_another_push_sql.erl", "/build/src/mod_another_push_keepalive_opt.erl", "/build/src/mod_another_push_keepalive.erl"], Results = [compile:file(Source, [{i, "'"$ejabberd_include"'"}, report_errors, report_warnings, debug_info, {outdir, "/build/ebin"}]) || Source <- Sources], case lists:all(fun(Result) -> is_tuple(Result) andalso element(1, Result) =:= ok end, Results) of true -> halt(0); false -> io:format("~p~n", [Results]), halt(1) end.'); \
    # the eunit suite against the beams just built; a red test fails the build
    mkdir -p /build/testbeam; \
    cp test/ejabberd_test.yml /build/testbeam/; \
    # the storage tests run a second node (Mnesia clustering): epmd first
    "$(dirname "$erl")/epmd" -daemon; \
    (cd "$ejabberd_root/bin"; "$erl" -boot "$clean_boot" -boot_var RELEASE_LIB ../lib -noshell -pa "$ejabberd_root/lib"/*/ebin -pa /build/ebin -pa /build/testbeam -pa /build/eunit/ebin \
      -eval '{ok, _} = compile:file("/build/test/mod_another_push_tests.erl", [{i, "'"$ejabberd_include"'"}, {i, "/build"}, report_errors, report_warnings, {outdir, "/build/testbeam"}]), case eunit:test([mod_another_push_tests], [verbose]) of ok -> halt(0); _ -> halt(1) end.'); \
    package_root="/out/root"; \
    mkdir -p "$package_root/DEBIAN" "$package_root$ejabberd_ebin" \
      "$package_root/usr/share/doc/ejabberd-mod-another-push/examples"; \
    cp ebin/*.beam "$package_root$ejabberd_ebin/"; \
    cp README.md "$package_root/usr/share/doc/ejabberd-mod-another-push/"; \
    cp conf/mod_another_push.yml "$package_root/usr/share/doc/ejabberd-mod-another-push/examples/"; \
    printf '%s\n' \
      'Package: ejabberd-mod-another-push' \
      "Version: ${MOD_ANOTHER_PUSH_VERSION}+ejabberd${EJABBERD_VERSION}" \
      "Architecture: $(dpkg --print-architecture)" \
      "Depends: ejabberd (= ${EJABBERD_VERSION})" \
      'Conflicts: ejabberd-mod-fpush' \
      'Replaces: ejabberd-mod-fpush' \
      'Maintainer: Narayana OU' \
      'Section: net' \
      'Priority: optional' \
      'Description: AnotherIM XEP-0357 push router for ejabberd' \
      ' Fork of mod_push for AnotherIM call-aware routing; replaces' \
      ' ejabberd-mod-fpush (module mod_fpush), whose stored registrations it keeps.' \
      > "$package_root/DEBIAN/control"; \
    dpkg-deb --build --root-owner-group "$package_root" \
      "/out/ejabberd-mod-another-push_${MOD_ANOTHER_PUSH_VERSION}+ejabberd${EJABBERD_VERSION}_$(dpkg --print-architecture).deb"

FROM scratch AS artifact
COPY --from=package /out/*.deb /
