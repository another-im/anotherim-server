# make check's DNS query for a machine without dig, drill or host, read by
# scripts/check.sh: the Erlang resolver of the server's own image, in a container
# that lives for one query (ENGINE, the deployment's IMAGE).
#
#   ejabberd_query TYPE NAME [NAMESERVER]
#
# prints the records' data a line each, as dig +short does; exit 2 when no
# server answered.
ejabberd_query() {
    "$ENGINE" run --rm --entrypoint sh "$(saved compose.env IMAGE)" -c '
        erl=$(ls /opt/ejabberd-*/erts-*/bin/erl 2>/dev/null | head -1)
        boot=$(ls /opt/ejabberd-*/releases/*/start_clean.boot 2>/dev/null | head -1)
        cd /tmp && exec "${erl:-erl}" -noshell ${boot:+-boot "${boot%.boot}" -boot_var RELEASE_LIB "${boot%/releases/*}/lib"} -eval "
            [T, N | R] = init:get_plain_arguments(),
            Type = list_to_atom(string:lowercase(T)),
            Opts = case R of
                [NS] -> {ok, A} = inet:getaddr(NS, inet), [{nameservers, [{A, 53}]}, {recurse, false}];
                [] -> []
            end,
            Dot = fun(\".\") -> \".\"; (H) -> H ++ \".\" end,
            Fmt = fun(a, A) -> inet:ntoa(A);
                     (aaaa, A) -> inet:ntoa(A);
                     (srv, {P, W, Port, H}) -> io_lib:format(\"~b ~b ~b ~s\", [P, W, Port, Dot(H)]);
                     (mx, {P, H}) -> io_lib:format(\"~b ~s\", [P, Dot(H)]);
                     (txt, L) -> lists:join(\" \", [[34, S, 34] || S <- L]);
                     (soa, {M, _, _, _, _, _, _}) -> Dot(M);
                     (_, H) -> Dot(H)
                  end,
            case inet_res:resolve(N, in, Type, Opts, 5000) of
                {ok, Msg} ->
                    [io:format(\"~s~n\", [Fmt(Type, inet_dns:rr(RR, data))])
                     || RR <- inet_dns:msg(Msg, anlist), inet_dns:rr(RR, type) =:= Type],
                    halt(0);
                {error, nxdomain} -> halt(0);
                {error, {nxdomain, _}} -> halt(0);
                _ -> halt(2)
            end." -extra "$@"' sh "$@"
}
