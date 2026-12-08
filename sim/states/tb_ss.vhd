-- Save-state proof (docs/STATES.md section 7).
--
-- ma: the reference, runs from reset to MAXC without a stop, recording
--     every machine clock (tb_mach ROLE 0).
-- mb: the machine under test, same cartridge, same inputs per machine
--     cycle, started a few clocks later. It is stopped at random points and
--     saved (chain burst, rotating; both RAMs read through the session
--     port); now and then it runs on and is then loaded back to an earlier
--     save, sometimes after being reset and run in between (so the load
--     lands on an unrelated state). Every machine clock it runs is compared
--     with the reference's at the same machine cycle.
-- mp: measures the chain length (zeros in, then a single one).
-- At the end ma and mb, both at MAXC, are saved: chain and RAMs must match.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use work.tb_pkg.all;

entity tb_ss is
	generic(HEX: string := "test.hex"; ROMSZ: integer := 4096; BS: integer := 0; SC: std_logic := '0';
	        MAXC: integer := 600000; SEED: integer := 1; NEXP: integer := 1042;
	        MUT: integer := 0);   -- 4: one RIOT RAM byte (0x80) not written back on a load, 5: the bank's low bit loaded wrong (run.sh)
end;

architecture sim of tb_ss is
	constant NRAM: integer := 2048 + 128;
	type sl3 is array (0 to 2) of std_logic;
	type v8_3 is array (0 to 2) of std_logic_vector(7 downto 0);
	type v12_3 is array (0 to 2) of std_logic_vector(11 downto 0);
	type i3 is array (0 to 2) of integer;
	signal clk: std_logic := '0';
	signal ce, ss_en, ss_i, ss_o, ldm, frc, nocmp, ssm_we: sl3 := (others => '0');
	signal sv_rom, sv_in, rom_do, inv, ssm_d, ssm_q: v8_3 := (others => x"00");
	signal ssm_a: v12_3 := (others => x"000");
	signal sv_mc, mc, ncmp: i3 := (others => 0);
begin
	clk <= not clk after 1 ns;

	ma: entity work.tb_mach generic map(HEX, ROMSZ, BS, SC, 0) port map(clk, ce(0), ss_en(0), ss_i(0), ss_o(0), ldm(0),
		sv_rom(0), sv_in(0), sv_mc(0), rom_do(0), inv(0), mc(0), frc(0), nocmp(0), ssm_we(0), ssm_a(0), ssm_d(0), ssm_q(0), ncmp(0));
	mb: entity work.tb_mach generic map(HEX, ROMSZ, BS, SC, 1) port map(clk, ce(1), ss_en(1), ss_i(1), ss_o(1), ldm(1),
		sv_rom(1), sv_in(1), sv_mc(1), rom_do(1), inv(1), mc(1), frc(1), nocmp(1), ssm_we(1), ssm_a(1), ssm_d(1), ssm_q(1), ncmp(1));
	mp: entity work.tb_mach generic map(HEX, ROMSZ, BS, SC, 2) port map(clk, ce(2), ss_en(2), ss_i(2), ss_o(2), ldm(2),
		sv_rom(2), sv_in(2), sv_mc(2), rom_do(2), inv(2), mc(2), frc(2), nocmp(2), ssm_we(2), ssm_a(2), ssm_d(2), ssm_q(2), ncmp(2));

	process
		type bits_t is array (0 to 4095) of std_logic;
		type mem_t is array (0 to NRAM - 1) of std_logic_vector(7 downto 0);
		type snap_t is record
			bits: bits_t; mem: mem_t; rom: std_logic_vector(7 downto 0); inp: std_logic_vector(7 downto 0); mc: integer;
		end record;
		variable n: integer := 0;
		variable cur, s, fa, fb: snap_t;
		variable s1, s2: positive := 1;
		variable x: real;
		variable l: line;
		variable nsave, nload, ntrash: integer := 0;
		variable c_wsync, c_hmove, c_mid, c_tim, c_snd, c_pic, c_rst, c_vbl, c_bank: integer := 0;
		variable pending: boolean := false;
		variable t_load, last_t: integer := 0;
		variable trash: boolean;
		variable k: integer;
		-- DPC (BS 7): music fetchers 5-7, read from consecutive saves with no
		-- load between: [fetcher][music on] pairs seen, and pairs where the
		-- counter moved; prv/prv_ok the previous save
		type dpc_t is array (5 to 7, boolean) of integer;
		variable d_pairs, d_moved: dpc_t := (others => (others => 0));
		variable prv: snap_t;
		variable prv_ok: boolean := false;
		variable d_bad: integer := 0;
		variable mo, mo2: boolean;
		-- chain positions, counted from ss_i (the order of the ss_* segments in
		-- the upstream files: A2601top's own registers, cartridge RAM output,
		-- paddles, then the CPU, the RIOT and the TIA); a multi-bit register
		-- starts with its top bit. The saved bits come out of ss_o last
		-- position first: position p is bits(n - 1 - p)
		constant P_RST: integer := 0;        -- A2601top rst
		constant P_BANK: integer := 28;      -- A2601top bank(3 downto 0)
		constant P_E7B: integer := 360;      -- A2601top e7_bank0(2 downto 0)
		constant P_MCYCLE: integer := 629;   -- T65 MCycle(2 downto 0)
		constant P_TIMINT: integer := 684;   -- A6532 timer_intr
		constant P_HBLANK: integer := 695;   -- TIA hblank
		constant P_HMOVE: integer := 700;    -- TIA hmove
		constant P_WSYNC: integer := 701;    -- TIA wsync
		constant P_VBLANK: integer := 749;   -- TIA vblank
		constant P_AUDV0: integer := 864;    -- TIA a0_vol(3 downto 0)
		constant P_HMCNT: integer := 884;    -- TIA hmove_cntr(3 downto 0)
		constant P_DPCCNT: integer := 55;    -- A2601top DpcCounters(0..7)(10 downto 0), 11 each
		constant P_DPCTOP: integer := 143;   -- A2601top DpcTops(0..7), 8 each
		constant P_DPCMUS: integer := 335;   -- A2601top DpcMusicModes(0..2)(7 downto 0), 8 each (bit 4 the mode)


		impure function bit(sn: snap_t; p: integer) return std_logic is begin return sn.bits(n - 1 - p); end;
		impure function field(sn: snap_t; p, w: integer) return integer is
			variable v: integer := 0;
		begin
			for j in 0 to w - 1 loop
				v := v * 2; if sn.bits(n - 1 - p - j) = '1' then v := v + 1; end if;
			end loop;
			return v;
		end;
		impure function rnd(lo, hi: integer) return integer is
		begin
			uniform(s1, s2, x);
			return lo + integer(floor(x * real(hi - lo + 1)));
		end;
		procedure say(str: string) is begin write(l, str); writeline(output, l); end;
		-- one clock: the reference runs until MAXC
		procedure tick is
		begin
			wait until falling_edge(clk);
			if mc(0) < MAXC then ce(0) <= '1'; else ce(0) <= '0'; end if;
		end;
		procedure run_to(i: integer; target: integer) is
		begin
			while mc(i) < target loop
				ce(i) <= '1'; tick;
			end loop;
			ce(i) <= '0';
		end;
		procedure idle(c: integer) is begin for j in 1 to c loop tick; end loop; end;
		-- chain burst of n clocks: load (feed sn.bits) or save (rotate,
		-- capture into sn.bits); the wrapper stand-ins load with it
		procedure burst(i: integer; sn: inout snap_t; load: boolean) is
		begin
			if load then
				sv_rom(i) <= sn.rom; sv_in(i) <= sn.inp; sv_mc(i) <= sn.mc; ldm(i) <= '1';
			else
				ldm(i) <= '0';
			end if;
			for j in 0 to n - 1 loop
				if load then ss_i(i) <= sn.bits(j); else sn.bits(j) := ss_o(i); ss_i(i) <= ss_o(i); end if;
				if load and MUT = 5 and j = n - 1 - (P_BANK + 3) then ss_i(i) <= not sn.bits(j); end if;
				ss_en(i) <= '1'; ce(i) <= '1';
				tick;
			end loop;
			ss_en(i) <= '0'; ce(i) <= '0'; ldm(i) <= '0';
			tick;
			if not load then sn.rom := rom_do(i); sn.inp := inv(i); sn.mc := mc(i); end if;
		end;
		function ram_addr(j: integer) return std_logic_vector is
		begin
			if j < 2048 then return std_logic_vector(to_unsigned(j, 12));
			else return std_logic_vector(to_unsigned(16#800# + j - 2048, 12)); end if;
		end;
		procedure ram_read(i: integer; sn: inout snap_t) is
		begin
			for j in 0 to NRAM loop
				if j > 0 then sn.mem(j - 1) := ssm_q(i); end if;
				if j < NRAM then ssm_a(i) <= ram_addr(j); end if;
				tick;
			end loop;
		end;
		procedure ram_write(i: integer; sn: inout snap_t) is
		begin
			for j in 0 to NRAM - 1 loop
				ssm_a(i) <= ram_addr(j); ssm_d(i) <= sn.mem(j); ssm_we(i) <= '1';
				if MUT = 4 and j = 2048 then ssm_we(i) <= '0'; end if;
				tick;
			end loop;
			ssm_we(i) <= '0';
			tick;
		end;
		procedure save(i: integer; sn: inout snap_t) is
		begin
			idle(rnd(0, 4));
			burst(i, sn, false);
			ram_read(i, sn);
			idle(rnd(0, 4));
		end;
		procedure load(i: integer; sn: inout snap_t) is
		begin
			idle(rnd(0, 4));
			ram_write(i, sn);
			burst(i, sn, true);
			idle(rnd(0, 4));
		end;
	begin
		s1 := SEED; s2 := 7;
		-- the chain length, on mp: zeros through, then one 1
		ss_en(2) <= '1'; ce(2) <= '1'; ss_i(2) <= '0';
		for j in 1 to 5000 loop tick; end loop;
		ss_i(2) <= '1'; tick; ss_i(2) <= '0';
		k := 1;
		while ss_o(2) /= '1' loop tick; k := k + 1; exit when k > 5000; end loop;
		ss_en(2) <= '0'; ce(2) <= '0';
		n := k;
		say("chain length " & integer'image(n) & " (expected " & integer'image(NEXP) & ")");
		if n /= NEXP then say("FAIL: chain length"); std.env.finish; end if;

		-- the reference starts at once (tick), the machine under test 10 clocks later
		idle(10);
		while mc(1) < MAXC loop
			run_to(1, mc(1) + rnd(1, minimum(6000, MAXC - mc(1))));
			save(1, cur); nsave := nsave + 1;
			-- where the machine stood, read from the saved chain (positions below)
			if bit(cur, P_WSYNC) = '1' then c_wsync := c_wsync + 1; end if;
			if bit(cur, P_HMOVE) = '1' or field(cur, P_HMCNT, 4) /= 0 then c_hmove := c_hmove + 1; end if;
			if field(cur, P_MCYCLE, 3) /= 0 then c_mid := c_mid + 1; end if;
			if bit(cur, P_TIMINT) = '1' then c_tim := c_tim + 1; end if;
			if field(cur, P_AUDV0, 4) /= 0 then c_snd := c_snd + 1; end if;
			if bit(cur, P_VBLANK) = '0' and bit(cur, P_HBLANK) = '0' then c_pic := c_pic + 1; end if;
			if bit(cur, P_VBLANK) = '1' then c_vbl := c_vbl + 1; end if;
			if bit(cur, P_RST) = '1' then c_rst := c_rst + 1; end if;
			if field(cur, P_BANK, 4) /= 0 or field(cur, P_E7B, 3) /= 0 then c_bank := c_bank + 1; end if;
			-- DPC music fetchers: a pair of saves with the mode the same at
			-- both ends (it changes only once a frame, the saves are at most
			-- 6000 cycles apart, so it held between). Music on: reads must not
			-- step the counter. Music off: the cartridge reads each fetcher
			-- every line (228 colour clocks) but for about five lines at the frame
			-- change (setup, VSYNC), so over 2000+ (9 lines) the counter must have moved.
			-- Only once the cartridge has set the fetcher up (its top not 0).
			if BS = 7 and prv_ok then
				for f in 5 to 7 loop
					mo := bit(prv, P_DPCMUS + 8 * (f - 5) + 3) = '1';
					mo2 := bit(cur, P_DPCMUS + 8 * (f - 5) + 3) = '1';
					if mo = mo2 and field(prv, P_DPCTOP + 8 * f, 8) /= 0 and (mo or cur.mc - prv.mc >= 2000) then
						d_pairs(f, mo) := d_pairs(f, mo) + 1;
						if field(prv, P_DPCCNT + 11 * f, 11) /= field(cur, P_DPCCNT + 11 * f, 11) then
							d_moved(f, mo) := d_moved(f, mo) + 1;
						end if;
					end if;
				end loop;
			end if;
			prv := cur; prv_ok := true;
			if pending and mc(1) >= t_load then
				trash := rnd(0, 2) = 0;
				if trash then
					-- reset it and run it somewhere else first (not compared)
					nocmp(1) <= '1'; frc(1) <= '1';
					run_to(1, mc(1) + rnd(100, 3000));
					frc(1) <= '0';
					run_to(1, mc(1) + rnd(1, 20000));
					nocmp(1) <= '0';
					ntrash := ntrash + 1;
				end if;
				load(1, s); nload := nload + 1; pending := false;
				prv_ok := false;
			elsif not pending and mc(1) > last_t and rnd(0, 3) = 0 then
				s := cur; pending := true;
				t_load := minimum(mc(1) + rnd(1, 40000), MAXC - 1);
				last_t := t_load;
			end if;
		end loop;

		-- both at MAXC: everything must match
		while ce(0) = '1' or mc(0) < MAXC loop tick; end loop;
		save(0, fa); save(1, fb);
		k := 0;
		for j in 0 to n - 1 loop if fa.bits(j) /= fb.bits(j) then k := k + 1; end if; end loop;
		for j in 0 to NRAM - 1 loop if fa.mem(j) /= fb.mem(j) then k := k + 1; end if; end loop;
		if fa.rom /= fb.rom or fa.inp /= fb.inp or fa.mc /= fb.mc then k := k + 1; end if;
		say("machine cycles " & integer'image(MAXC) & ", compared " & integer'image(ncmp(1)) &
		    ", saves " & integer'image(nsave) & ", loads " & integer'image(nload) & " (" & integer'image(ntrash) & " after reset and run)");
		say("saves taken: in WSYNC " & integer'image(c_wsync) & ", in HMOVE " & integer'image(c_hmove) &
		    ", mid-instruction " & integer'image(c_mid) & ", RIOT timer expired " & integer'image(c_tim) &
		    ", tone on " & integer'image(c_snd) & ", in picture " & integer'image(c_pic) &
		    ", in VBLANK " & integer'image(c_vbl) & ", in reset " & integer'image(c_rst) &
		    ", bank not 0 " & integer'image(c_bank));
		if BS = 7 then
			for f in 5 to 7 loop
				say("DPC fetcher " & integer'image(f) & ": music on " & integer'image(d_pairs(f, true)) &
				    " save pairs, counter moved in " & integer'image(d_moved(f, true)) &
				    "; music off " & integer'image(d_pairs(f, false)) & ", moved in " & integer'image(d_moved(f, false)));
				if d_pairs(f, true) = 0 or d_pairs(f, false) = 0 or d_moved(f, true) /= 0 or d_moved(f, false) /= d_pairs(f, false) then
					d_bad := d_bad + 1;
				end if;
			end loop;
		end if;
		if d_bad /= 0 then
			say("FAIL: DPC music fetchers: a case not reached, or a counter stepped with music on or stood with music off");
		elsif k /= 0 then
			say("FAIL: final state differs in " & integer'image(k) & " places");
		else
			say("PASS");
		end if;
		std.env.finish;
	end process;
end;
