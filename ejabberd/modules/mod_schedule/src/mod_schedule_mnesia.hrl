%%% mod_schedule_mnesia's record, also read by the tests.
-record(schedule, {key           :: {binary(), binary(), binary()},   % {LUser, LServer, Id}
		   us            :: {binary(), binary()},
		   server_host   :: binary(),
		   peer          :: binary(),
		   msgid         :: binary(),
		   at            :: integer(),			% microseconds
		   silent = false :: boolean(),
		   status = scheduled :: scheduled | releasing | released | failed,
		   reason = <<>> :: binary(),
		   text = <<>>   :: binary(),
		   released = 0  :: integer(),			% when claimed (releasing) or sent
		   node          :: node() | undefined,		% the node that claimed it
		   xml           :: binary(),
		   created       :: integer()}).
