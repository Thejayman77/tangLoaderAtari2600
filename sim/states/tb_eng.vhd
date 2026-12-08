-- Save-state engine test (docs/STATES.md section 11.1): the machine with its
-- engine (a26_machine), driven through the core-register port the way the
-- S3 drives it, with the shell's handshake modelled (one access at a time;
-- a failure if nothing answers within 65,535 pixel clocks).
--
-- ua: the reference, runs from launch to MAXC without a stop, recording
--     every machine clock.
-- ub: the machine under test: paused at random points and saved through the
--     engine (open, save burst, chain buffer and RAMs read, close, unpause);
--     now and then loaded back to an earlier save (verified load: RAMs and
--     buffer written and read back, load burst, save burst and the buffer
--     compared, commit), sometimes after a reset and a run elsewhere. Every
--     machine clock it runs is compared with the reference's.
-- Once each, mid-run, a load that must fail and leave the machine frozen
-- (invalid, clock held, nothing rebuilt), each followed by a good load:
-- a partial RAM write, a chain upload cut short, a wrong signature, a close
-- before commit, a commit after a RAM write. realign must pulse at commits
-- and nowhere else. The ROM's CRC-32 must match the one given (zlib).
-- At MAXC both are saved through their engines: chain and RAMs must match.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.tb_pkg.all;

entity tb_unit is
	generic(HEX: string; ROMSZ: integer; BS: integer; ROLE: integer; MAXC: integer);
	port(
		pclk:    in std_logic;
		pause:   in std_logic;
		launch:  in std_logic;                     -- hold: the ROM streams into the CRC
		frc:     in std_logic;                     -- force the machine's reset
		ldmc:    in std_logic;                     -- take sv_mc as the machine cycle count
		sv_mc:   in integer;
		nocmp:   in std_logic;
		mc:      buffer integer := 0;
		ncmp:    buffer integer := 0;
		nrealign: buffer integer := 0;
		req:     in std_logic;
		we:      in std_logic;
		addr:    in std_logic_vector(15 downto 0);
		wdata:   in std_logic_vector(7 downto 0);
		ack:     out std_logic;
		rdata:   out std_logic_vector(7 downto 0)
	);
end;

architecture sim of tb_unit is
	type rom_t is array (0 to 65535) of std_logic_vector(7 downto 0);
	impure function load return rom_t is
		file f: text open read_mode is HEX;
		variable l: line; variable r: rom_t := (others => x"00"); variable v: std_logic_vector(7 downto 0);
	begin
		for i in 0 to ROMSZ - 1 loop readline(f, l); hread(l, v); r(i) := v; end loop;
		return r;
	end;
	constant ROM: rom_t := load;
	signal mclk, ce, ce_l, due, ce_run, freeze, realign, tick: std_logic := '0';
	signal cnt: integer range 0 to 15 := 0;
	signal rom_a: std_logic_vector(15 downto 0);
	signal rom_q: std_logic_vector(7 downto 0) := x"00";
	signal in_p: std_logic_vector(17 downto 0) := (others => '1');
	signal mres: std_logic := '1';
	signal vs, hs, hb, vb: std_logic;
	signal colu: std_logic_vector(6 downto 0);
	signal a0, a1: std_logic_vector(3 downto 0);
	signal crc_clr, crc_wr: std_logic := '0';
	signal crc_addr: std_logic_vector(16 downto 0) := (others => '0');
	signal crc_data: std_logic_vector(7 downto 0) := x"00";
	signal launch_q: std_logic := '0';
	signal sidx: integer := 0;
	signal running: std_logic := '0';
begin
	-- the DQCE: ce taken while the pixel clock is low, the machine's edge on
	-- the next rising edge
	process(pclk) begin if falling_edge(pclk) then ce_l <= ce; end if; end process;
	mclk <= pclk and ce_l;

	-- a26_clock, as far as the engine sees it: a machine edge due every 16
	-- pixel clocks, ce_run on it unless paused, frozen or past MAXC
	process(pclk)
		variable k: integer;
		variable v: std_logic_vector(7 downto 0);
	begin
		if rising_edge(pclk) then
			cnt <= (cnt + 1) mod 16;
			due <= '1' when cnt = 15 else '0';
			if cnt = 15 and running = '1' and pause = '0' and freeze = '0' and mc < MAXC then ce_run <= '1'; else ce_run <= '0'; end if;
			tick <= ce_run;
			if ldmc = '1' then
				mc <= sv_mc;
			elsif ce_run = '1' then
				mc <= mc + 1;            -- the machine clocks on this edge
			end if;
			-- inputs for the next machine clock
			if ldmc = '1' then k := sv_mc + 1; elsif ce_run = '1' then k := mc + 2; else k := mc + 1; end if;
			v := inputs(k, frc);
			mres <= v(7);
			-- {p2 RLDU F2 F, p1 R L D U F2 F, start, select, colour, dif R, dif L, 0} (a2600_top.v)
			in_p <= "111111" & v(0) & v(1) & v(3) & v(2) & '1' & v(4) & v(5) & v(6) & '1' & "11" & '0';
			if realign = '1' then nrealign <= nrealign + 1; end if;
		end if;
	end process;

	-- launch: the ROM streams into the CRC while held
	process(pclk)
	begin
		if rising_edge(pclk) then
			launch_q <= launch;
			crc_clr <= '0'; crc_wr <= '0';
			if launch = '1' and launch_q = '0' then crc_clr <= '1'; sidx <= 0; end if;
			if launch = '1' and launch_q = '1' and sidx < ROMSZ then
				crc_wr <= '1'; crc_addr <= std_logic_vector(to_unsigned(sidx, 17));
				crc_data <= ROM(sidx); sidx <= sidx + 1;
			end if;
			if launch = '0' and launch_q = '1' then running <= '1'; end if;
		end if;
	end process;

	process(mclk) begin if rising_edge(mclk) then rom_q <= ROM(to_integer(unsigned(rom_a))); end if; end process;

	m: entity work.a26_machine port map (
		pclk => pclk, mclk => mclk, due => due, ce_run => ce_run, ce => ce, freeze => freeze, realign => realign,
		hold => launch, pause => pause, running => running, can_run => '1', mreset => mres or frc or launch,
		crc_clr => crc_clr, crc_wr => crc_wr, crc_addr => crc_addr, crc_data => crc_data,
		bs_l => std_logic_vector(to_unsigned(BS, 5)), sc_l => '0',
		in_p => in_p, bs_m => std_logic_vector(to_unsigned(BS, 5)), sc_m => '0',
		rs_m => std_logic_vector(to_unsigned(ROMSZ, 17)), rom_a => rom_a, rom_q => rom_q,
		vsyn => vs, hsyn => hs, hbl => hb, vbl => vb, colu => colu, aud0 => a0, aud1 => a1,
		creg_req => req, creg_we => we, creg_addr => addr, creg_wdata => wdata, creg_ack => ack, creg_rdata => rdata);

	-- trace: what the machine shows one pixel clock after each machine clock
	process(pclk)
		variable t: tr_t; variable l: line;
	begin
		if rising_edge(pclk) then
			if tick = '1' then
				t := rom_a & colu & vs & hs & hb & vb & a0 & a1 & '0';
				if ROLE = 0 and mc <= MAXT then
					trace(mc) := t;
				elsif ROLE = 1 and nocmp = '0' and mc <= MAXT then
					ncmp <= ncmp + 1;
					if trace(mc) /= t then
						write(l, "FAIL: machine cycle " & integer'image(mc) & ": reference " & to_hstring(trace(mc)) & ", this machine " & to_hstring(t));
						writeline(output, l);
						std.env.finish;
					end if;
				end if;
			end if;
		end if;
	end process;
end;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use work.tb_pkg.all;

entity tb_eng is
	generic(HEX: string := "test.hex"; ROMSZ: integer := 4096; BS: integer := 0;
	        MAXC: integer := 300000; SEED: integer := 1; CRC: string := "00000000";
	        NBITS: integer := 1084);
end;

architecture sim of tb_eng is
	constant NB: integer := (NBITS + 7) / 8;
	constant NFAIL: integer := 7;
	constant NRAM: integer := 2048 + 128;
	type sl2 is array (0 to 1) of std_logic;
	type v8_2 is array (0 to 1) of std_logic_vector(7 downto 0);
	type v16_2 is array (0 to 1) of std_logic_vector(15 downto 0);
	type i2 is array (0 to 1) of integer;
	signal pclk: std_logic := '0';
	signal pause, launch, frc, ldmc, nocmp, req, we, ack: sl2 := (others => '0');
	signal wdata, rdata: v8_2 := (others => x"00");
	signal addr: v16_2 := (others => x"0000");
	signal sv_mc, mc, ncmp, nrl: i2 := (others => 0);
begin
	pclk <= not pclk after 1 ns;

	ua: entity work.tb_unit generic map(HEX, ROMSZ, BS, 0, MAXC) port map(pclk, pause(0), launch(0), frc(0), ldmc(0), sv_mc(0),
		nocmp(0), mc(0), ncmp(0), nrl(0), req(0), we(0), addr(0), wdata(0), ack(0), rdata(0));
	ub: entity work.tb_unit generic map(HEX, ROMSZ, BS, 1, MAXC) port map(pclk, pause(1), launch(1), frc(1), ldmc(1), sv_mc(1),
		nocmp(1), mc(1), ncmp(1), nrl(1), req(1), we(1), addr(1), wdata(1), ack(1), rdata(1));

	process
		type chain_t is array (0 to 255) of std_logic_vector(7 downto 0);
		type ram_t is array (0 to NRAM - 1) of std_logic_vector(7 downto 0);
		type snap_t is record chain: chain_t; ram: ram_t; mc: integer; end record;
		variable cur, s, fa, fb: snap_t;
		variable s1, s2: positive := 1;
		variable x: real;
		variable l: line;
		variable nsave, nload, ntrash, ncommit, maxlat, burstlat: integer := 0;
		variable pending: boolean := false;
		variable t_load, last_t: integer := 0;
		variable d: std_logic_vector(7 downto 0);
		variable k, m0, r0: integer;
		variable fails_done: integer := 0;
		variable crcv: std_logic_vector(31 downto 0);

		procedure say(str: string) is begin write(l, str); writeline(output, l); end;
		procedure fail(str: string) is begin say("FAIL: " & str); std.env.finish; end;
		impure function rnd(lo, hi: integer) return integer is
		begin
			uniform(s1, s2, x);
			return lo + integer(floor(x * real(hi - lo + 1)));
		end;
		procedure tick is begin wait until rising_edge(pclk); end;
		procedure idle(c: integer) is begin for j in 1 to c loop tick; end loop; end;
		-- one register access through the shell's handshake: a request for one
		-- clock, then up to 65,535 clocks for the answer
		procedure acc(i: integer; a: integer; w: boolean; wd: std_logic_vector(7 downto 0);
		              rd: out std_logic_vector(7 downto 0); lat: out integer) is
			variable n: integer := 0;
		begin
			addr(i) <= std_logic_vector(to_unsigned(a, 16)); wdata(i) <= wd;
			if w then we(i) <= '1'; else we(i) <= '0'; end if;
			req(i) <= '1'; tick; req(i) <= '0';
			loop
				exit when ack(i) = '1';
				n := n + 1;
				if n >= 65535 then fail("register " & to_hstring(std_logic_vector(to_unsigned(a, 16))) & ": no answer within the shell's timeout"); end if;
				tick;
			end loop;
			rd := rdata(i); lat := n;
			if n > maxlat then maxlat := n; end if;
			tick;
		end;
		procedure wr(i: integer; a: integer; v: integer) is
			variable r: std_logic_vector(7 downto 0); variable n: integer;
		begin acc(i, a, true, std_logic_vector(to_unsigned(v, 8)), r, n); end;
		procedure wrv(i: integer; a: integer; v: std_logic_vector(7 downto 0)) is
			variable r: std_logic_vector(7 downto 0); variable n: integer;
		begin acc(i, a, true, v, r, n); end;
		procedure rd(i: integer; a: integer; v: out std_logic_vector(7 downto 0)) is
			variable n: integer;
		begin acc(i, a, false, x"00", v, n); end;
		procedure cmd(i: integer; c: integer) is
			variable r: std_logic_vector(7 downto 0); variable n: integer;
		begin
			acc(i, 16#D08#, true, std_logic_vector(to_unsigned(c, 8)), r, n);
			if c /= 3 and n > burstlat then burstlat := n; end if;
		end;
		procedure status(i: integer; v: out std_logic_vector(7 downto 0)) is
		begin rd(i, 16#D00#, v); end;
		procedure open_s(i: integer) is
			variable v: std_logic_vector(7 downto 0);
		begin
			pause(i) <= '1'; idle(rnd(1, 40));
			wr(i, 16#D00#, 1);
			for j in 1 to 100 loop
				status(i, v);
				exit when v(0) = '1';
				if j = 100 then fail("the session did not engage"); end if;
			end loop;
		end;
		procedure close_s(i: integer) is
		begin
			wr(i, 16#D00#, 0);
			idle(rnd(1, 40));
		end;
		procedure resume(i: integer) is begin pause(i) <= '0'; idle(2); end;

		procedure save(i: integer; sn: inout snap_t) is
			variable v: std_logic_vector(7 downto 0);
		begin
			open_s(i);
			cmd(i, 1);
			status(i, v);
			if v(2) /= '1' then fail("signature wrong after a save burst (status " & to_hstring(v) & ")"); end if;
			for j in 0 to NB - 1 loop rd(i, 16#1000# + j, sn.chain(j)); end loop;
			for j in 0 to NRAM - 1 loop rd(i, 16#2000# + j, sn.ram(j)); end loop;
			sn.mc := mc(i);
			close_s(i);
		end;

		-- a machine left frozen must not clock, and must report invalid
		procedure frozen(i: integer; why: string) is
			variable v: std_logic_vector(7 downto 0);
			variable m, r: integer;
		begin
			status(i, v);
			if v(3) /= '1' or v(4) = '1' then fail(why & ": not left invalid (status " & to_hstring(v) & ")"); end if;
			m := mc(i); r := nrl(i);
			resume(i); idle(3000);
			if mc(i) /= m then fail(why & ": the invalid machine ran"); end if;
			if nrl(i) /= r then fail(why & ": presentation rebuilt"); end if;
		end;

		-- the S3's load, steps chosen by how: 0 good; 1 partial RAM write and
		-- close; 2 chain upload cut short; 3 signature wrong; 4 close before
		-- commit; 5 RAM write after the bursts, then commit; 6 RAM write
		-- after the bursts, another save burst, then commit
		procedure load(i: integer; sn: snap_t; how: integer) is
			variable v: std_logic_vector(7 downto 0);
			variable ok: boolean := true;
		begin
			open_s(i);
			if how = 1 then
				for j in 0 to 99 loop wrv(i, 16#2000# + j, sn.ram(j)); end loop;
				close_s(i);
				return;
			end if;
			for j in 0 to NRAM - 1 loop wrv(i, 16#2000# + j, sn.ram(j)); end loop;
			if how = 2 then
				for j in 0 to NB - 1 loop wr(i, 16#1000# + j, 0); end loop;
				for j in 0 to NB / 2 loop wrv(i, 16#1000# + j, sn.chain(j)); end loop;
			else
				for j in 0 to NB - 1 loop wrv(i, 16#1000# + j, sn.chain(j)); end loop;
				if how = 3 then wrv(i, 16#1000# + NB - 1, sn.chain(NB - 1) xor x"04"); end if;
			end if;
			-- read back what reached the core
			if how = 0 then
				for j in 0 to NRAM - 1 loop rd(i, 16#2000# + j, v); if v /= sn.ram(j) then fail("RAM readback " & integer'image(j)); end if; end loop;
				for j in 0 to NB - 1 loop rd(i, 16#1000# + j, v); if v /= sn.chain(j) then fail("buffer readback " & integer'image(j)); end if; end loop;
			end if;
			cmd(i, 2);
			status(i, v);
			if how = 0 and v(2) /= '1' then fail("signature wrong after a good load burst"); end if;
			if (how = 2 or how = 3) and v(2) = '1' then fail("signature right after a bad upload"); end if;
			-- verify: rotate it out again and compare with the file's chain
			cmd(i, 1);
			if how = 0 then
				for j in 0 to NB - 1 loop rd(i, 16#1000# + j, v); if v /= sn.chain(j) then fail("chain after load differs, byte " & integer'image(j)); end if; end loop;
			end if;
			if how = 4 then close_s(i); return; end if;
			if how = 5 or how = 6 then wrv(i, 16#2000#, sn.ram(0)); end if;
			if how = 6 then cmd(i, 1); end if;
			cmd(i, 3);
			status(i, v);
			if how = 0 then
				if v(3) /= '0' or v(4) /= '1' then fail("good load not committed (status " & to_hstring(v) & ")"); end if;
				ncommit := ncommit + 1;
			else
				if v(4) = '1' or v(3) /= '1' then fail("bad load committed (case " & integer'image(how) & ")"); end if;
			end if;
			close_s(i);
		end;

		procedure good_load(i: integer; sn: snap_t) is
		begin
			nocmp(i) <= '1';
			load(i, sn, 0);
			sv_mc(i) <= sn.mc; ldmc(i) <= '1'; tick; ldmc(i) <= '0'; tick;
			nocmp(i) <= '0';
			resume(i);
			nload := nload + 1;
			if nrl(i) /= ncommit then fail("realign count " & integer'image(nrl(i)) & ", commits " & integer'image(ncommit)); end if;
		end;
		procedure run_to(i: integer; target: integer) is
		begin
			while mc(i) < target and mc(i) < MAXC loop tick; end loop;
		end;
	begin
		s1 := SEED; s2 := 11;
		-- launch both: the ROM streams in, then they run
		-- (the machine under test a few machine clocks after the reference)
		launch <= (others => '1'); idle(ROMSZ + 20); launch(0) <= '0'; idle(100); launch(1) <= '0'; idle(4);
		rd(0, 16#D0F#, crcv(31 downto 24)); rd(0, 16#D0E#, crcv(23 downto 16));
		rd(0, 16#D0D#, crcv(15 downto 8));  rd(0, 16#D0C#, crcv(7 downto 0));
		say("ROM CRC-32 " & to_hstring(crcv) & " (expected " & CRC & ")");
		if to_hstring(crcv) /= CRC then fail("CRC-32"); end if;
		status(1, d);
		if d(1) /= '1' then fail("the game reports it cannot save"); end if;
		rd(1, 16#D01#, d); k := to_integer(unsigned(d)); rd(1, 16#D02#, d); k := k + 256 * to_integer(unsigned(d));
		if k /= NBITS then fail("chain bits " & integer'image(k)); end if;
		rd(1, 16#D20#, d); if d /= x"54" then fail("descriptor magic"); end if;

		-- ub is paused before the reference runs off: both start together
		while mc(1) < MAXC loop
			run_to(1, mc(1) + rnd(1, minimum(8000, MAXC - mc(1))));
			exit when mc(1) >= MAXC;
			save(1, cur); nsave := nsave + 1;
			resume(1);
			if pending and mc(1) >= t_load then
				if rnd(0, 2) = 0 then
					-- reset it and run it elsewhere first (not compared)
					nocmp(1) <= '1'; frc(1) <= '1';
					run_to(1, mc(1) + rnd(100, 2000));
					frc(1) <= '0';
					run_to(1, mc(1) + rnd(1, 10000));
					ntrash := ntrash + 1;
				end if;
				-- the failure cases, all at the first load, each left frozen
				while fails_done < NFAIL loop
					fails_done := fails_done + 1;
					nocmp(1) <= '1';
					if fails_done = 7 then load(1, s, 3); else load(1, s, fails_done); end if;
					case fails_done is
					when 1 => frozen(1, "partial RAM write");
					when 2 => frozen(1, "chain upload cut short");
					when 3 => frozen(1, "wrong signature");
					when 4 => frozen(1, "close before commit");
					when 5 => frozen(1, "commit after a RAM write");
					when 6 => frozen(1, "commit after a RAM write and a save burst");
					when others =>
						-- the bad signature of case 3 again, then a relaunch:
						-- a save must work (the launch restores the signature)
						frozen(1, "wrong signature before relaunch");
						launch(1) <= '1'; idle(ROMSZ + 20); launch(1) <= '0'; idle(4);
						status(1, d);
						if d(3) /= '0' then fail("relaunch left the machine invalid"); end if;
						run_to(1, mc(1) + 2000);
						save(1, fa); resume(1);
					end case;
				end loop;
				good_load(1, s); pending := false;
			elsif not pending and mc(1) > last_t and rnd(0, 2) = 0 then
				s := cur; pending := true;
				t_load := minimum(mc(1) + rnd(1, 30000), MAXC - 1);
				last_t := t_load;
			end if;
		end loop;

		-- both at MAXC: save both through their engines
		while mc(0) < MAXC or mc(1) < MAXC loop tick; end loop;
		save(0, fa); save(1, fb);
		k := 0;
		for j in 0 to NB - 1 loop if fa.chain(j) /= fb.chain(j) then k := k + 1; end if; end loop;
		for j in 0 to NRAM - 1 loop if fa.ram(j) /= fb.ram(j) then k := k + 1; end if; end loop;
		say("machine cycles " & integer'image(MAXC) & ", compared " & integer'image(ncmp(1)) &
		    ", saves " & integer'image(nsave) & ", loads " & integer'image(nload) & " (" & integer'image(ntrash) &
		    " after reset and run), failure cases " & integer'image(fails_done) & ", commits " & integer'image(ncommit));
		say("longest register answer " & integer'image(maxlat) & " clocks (burst " & integer'image(burstlat) & "), the shell waits 65535");
		if fails_done < NFAIL then fail("not every failure case ran (" & integer'image(fails_done) & ")"); end if;
		if nrl(1) /= ncommit or nrl(0) /= 0 then fail("realign pulses " & integer'image(nrl(1)) & "/" & integer'image(nrl(0))); end if;
		if k /= 0 then fail("final state differs in " & integer'image(k) & " places"); end if;
		say("PASS");
		std.env.finish;
	end process;
end;
