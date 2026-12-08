-- a26_machine: the Atari machine (upstream A2601top) with its save-state
-- engine (docs/STATES.md section 11.1).
--
-- Inside: the machine; the wrapper's machine-clock registers that are
-- machine state (the ROM's output register, by a chain copy beside the block
-- RAM's own as in ramx8, and the inputs in_m); a 16-bit signature register;
-- the engine on the pixel clock (session, bursts, chain buffer, the RAM
-- window, commit, the invalid state); the ROM's CRC-32.
--
-- Chain, from ss_i: signature (16), in_m (18), ROM output (8), the machine
-- (1042): 1084 bits. Bit j of the buffer (byte j/8, bit j mod 8) is the j-th
-- bit to leave ss_o on a save; a load shifts them in in the same order.
--
-- Core registers (answered here):
--   0xD00 W [0] open/close; R status: [0] engaged, [1] this game can save,
--         [2] signature OK, [3] invalid, [4] the last load committed
--   0xD01-0xD02 R chain bits; 0xD03 R engine version
--   0xD08 W 1 save burst, 2 load burst, 3 commit; answers when done
--   0xD0C-0xD0F R ROM CRC-32 (zlib), 0xD10 R cartridge type, 0xD11 R Superchip
--   0xD20-0xD5F R region descriptor
--   0x1000-0x10FF chain buffer
--   0x2000-0x287F the machine's RAMs (cartridge 0x000-0x7FF, RIOT 0x800-0x87F)
--
-- Copyright (C) 2026 JSJ Designs LLC. GPLv3.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity a26_machine is
	generic(NBITS: integer := 1084);
	port(
		pclk:     in  std_logic;
		mclk:     in  std_logic;                     -- pclk gated by the DQCE with ce
		due:      in  std_logic;                     -- a26_clock: a machine edge is due (ce timing)
		ce_run:   in  std_logic;                     -- a26_clock: ce for normal running
		ce:       out std_logic;                     -- to the DQCE
		freeze:   out std_logic;                     -- to a26_clock: no normal clocking
		realign:  out std_logic;                     -- one pclk at a commit
		engaged_o: out std_logic;                    -- a state session is engaged (a26_video's previews)
		hold:     in  std_logic;                     -- core_ctrl[0]
		pause:    in  std_logic;                     -- core_ctrl[1]
		running:  in  std_logic;                     -- a26_clock
		can_run:  in  std_logic;                     -- the game runs (not "can't run this")
		mreset:   in  std_logic;
		-- the ROM file as it streams in at launch (bytes below the media length)
		crc_clr:  in  std_logic;
		crc_wr:   in  std_logic;
		crc_addr: in  std_logic_vector(16 downto 0);
		crc_data: in  std_logic_vector(7 downto 0);
		bs_l:     in  std_logic_vector(4 downto 0);  -- cartridge type and Superchip as the core runs them
		sc_l:     in  std_logic;
		-- machine
		in_p:     in  std_logic_vector(17 downto 0); -- {p2 RLDU F2 F, p1 RLDU F2 F, reset, select, colour, dif R, dif L}
		bs_m:     in  std_logic_vector(4 downto 0);
		sc_m:     in  std_logic;
		rs_m:     in  std_logic_vector(16 downto 0);
		rom_a:    out std_logic_vector(15 downto 0);
		rom_q:    in  std_logic_vector(7 downto 0);  -- the ROM block RAM's registered output (mclk)
		vsyn, hsyn, hbl, vbl: out std_logic;
		colu:     out std_logic_vector(6 downto 0);
		aud0, aud1: out std_logic_vector(3 downto 0); -- held while frozen
		-- core registers
		creg_req:   in  std_logic;
		creg_we:    in  std_logic;
		creg_addr:  in  std_logic_vector(15 downto 0);
		creg_wdata: in  std_logic_vector(7 downto 0);
		creg_ack:   out std_logic := '0';
		creg_rdata: out std_logic_vector(7 downto 0) := x"00"
	);
end;

architecture rtl of a26_machine is
	constant VERSION: integer := 1;
	constant SIGV: std_logic_vector(15 downto 0) := x"C35A";
	constant NBYTES: integer := (NBITS + 7) / 8;

	-- machine-clock side
	signal chain_en, ss_i, m_ss_i, m_ss_o: std_logic;
	signal sig: std_logic_vector(15 downto 0) := SIGV;
	signal in_m: std_logic_vector(17 downto 0) := (others => '1');
	signal rdsh: std_logic_vector(7 downto 0) := x"00";
	signal rovr: std_logic := '0';
	signal rom_do: std_logic_vector(7 downto 0);
	signal ram_a: std_logic_vector(11 downto 0) := (others => '0');
	signal ram_we: std_logic := '0';
	signal ram_d, ram_qb: std_logic_vector(7 downto 0);
	signal m_aud0, m_aud1: std_logic_vector(3 downto 0);

	-- engine
	type buf_t is array (0 to 255) of std_logic_vector(7 downto 0);
	signal buf: buf_t := (others => x"00");
	signal ba: unsigned(7 downto 0) := (others => '0');
	signal bq: std_logic_vector(7 downto 0) := x"00";
	signal bw_en: std_logic := '0';                    -- the buffer's one write port
	signal bw_a: unsigned(7 downto 0) := (others => '0');
	signal bw_d: std_logic_vector(7 downto 0) := x"00";
	signal want, engaged, bursting, bload, invalid, committed, loaded, ramw: std_logic := '0';
	signal fr: std_logic := '0';
	signal qcnt: unsigned(3 downto 0) := (others => '0');
	signal bj: integer range 0 to NBITS := 0;
	signal sb: std_logic_vector(7 downto 0) := x"00";
	signal sig_ok: std_logic := '0';
	signal hold_q: std_logic := '0';
	signal realign_r: std_logic := '0';
	type st_t is (S_IDLE, S_PREP, S_BURST, S_DONE, S_BRD, S_RRD);
	signal st: st_t := S_IDLE;
	signal wait_n: unsigned(2 downto 0) := (others => '0');
	signal pend: std_logic := '0';                     -- an access is being answered later
	signal aud0_h, aud1_h: std_logic_vector(3 downto 0) := x"0";

	-- CRC-32
	signal crc, crc_l: std_logic_vector(31 downto 0) := (others => '0');
	signal crc_n: unsigned(16 downto 0) := (others => '0');
	signal crc_bad, crc_ok: std_logic := '0';

	function crc8(c: std_logic_vector(31 downto 0); d: std_logic_vector(7 downto 0)) return std_logic_vector is
		variable r: std_logic_vector(31 downto 0) := c;
	begin
		for i in 0 to 7 loop
			if (r(0) xor d(i)) = '1' then r := ('0' & r(31 downto 1)) xor x"EDB88320";
			else r := '0' & r(31 downto 1); end if;
		end loop;
		return r;
	end;

	-- region descriptor (docs/STATES.md 12.3): "TLSD", version 2, 4 regions,
	-- 48 bytes; per machine region kind, flags, core address (LE), length
	-- (LE); the preview (kind 3, 16 bytes) also width, maximum rows, stream
	-- address (3 bytes LE) and its index bits (7); its palette (kind 4): 128
	-- colors of 4 bytes (R, G, B, 0) at 0x3800 (a2600_top.v)
	type desc_t is array (0 to 63) of std_logic_vector(7 downto 0);
	constant DESC: desc_t := (
		x"54", x"4C", x"53", x"44", x"02", x"04", x"30", x"00",
		x"01", x"00", x"00", x"10", std_logic_vector(to_unsigned(NBYTES, 8)), x"00", x"00", x"00",
		x"02", x"00", x"00", x"20", x"80", x"08", x"00", x"00",
		x"03", x"00", x"00", x"40", x"00", x"96", x"00", x"00", x"A0", x"00", x"F0", x"00", x"00", x"00", x"50", x"07",
		x"04", x"00", x"00", x"38", x"00", x"02", x"00", x"00",
		others => x"00");
begin
	-- ---------------------------------------------------------------- machine clock
	chain_en <= bursting;
	ce <= ce_run or (due and bursting);
	freeze <= fr;
	engaged_o <= engaged;
	realign <= realign_r;

	process(mclk)
	begin
		if rising_edge(mclk) then
			if chain_en = '1' then
				sig <= ss_i & sig(15 downto 1);
				in_m <= sig(0) & in_m(17 downto 1);
				rdsh <= in_m(0) & rom_do(7 downto 1);
				rovr <= '1';
			else
				in_m <= in_p;
				rovr <= '0';
				-- a launch puts the signature back (a failed load may have
				-- left anything in it); bursts never run during the reset
				if mreset = '1' then sig <= SIGV; end if;
			end if;
		end if;
	end process;
	-- the ROM output the machine sees: the chain's copy after a burst, until
	-- the next machine clock reads the ROM again
	rom_do <= rdsh when rovr = '1' else rom_q;
	m_ss_i <= rom_do(0);

	machine: entity work.A2601top port map (
		reset => mreset, clk => mclk, vid_clk => mclk, aud0 => m_aud0, aud1 => m_aud1,
		O_VSYNC => vsyn, O_HSYNC => hsyn, O_HBLANK => hbl, O_VBLANK => vbl,
		O_VIDEO_R => open, O_VIDEO_G => open, O_VIDEO_B => open, O_COLU => colu,
		p1_l => in_m(10), p1_r => in_m(11), p1_u => in_m(8), p1_d => in_m(9), p1_f => in_m(6), p1_f2 => in_m(7),
		p2_l => in_m(16), p2_r => in_m(17), p2_u => in_m(14), p2_d => in_m(15), p2_f => in_m(12), p2_f2 => in_m(13),
		f_paddle_ena12 => '0', f_paddle_ena34 => '0',
		p_1 => '1', paddle_1 => x"00", p_2 => '1', paddle_2 => x"00", p_3 => '1', paddle_3 => x"00", p_4 => '1', paddle_4 => x"00",
		p_type => "00", p_start => in_m(5), p_select => in_m(4), p_color => in_m(3),
		sc => sc_m, force_bs => bs_m, rom_a => rom_a, rom_do => rom_do, rom_size => rs_m,
		pause => '0', pal => '0', p_dif => in_m(2 downto 1), decomb => '0',
		ss_en => chain_en, ss_i => m_ss_i, ss_o => m_ss_o,
		ssm_clk => pclk, ssm_we => ram_we, ssm_a => ram_a, ssm_d => ram_d, ssm_q => ram_qb);

	-- a save rotates (ss_o back in); a load feeds the buffer's bit bj
	ss_i <= bq(bj mod 8) when bload = '1' else m_ss_o;

	-- sound held while frozen (a burst moves the TIA's registers)
	process(pclk)
	begin
		if rising_edge(pclk) then
			if fr = '0' then aud0_h <= m_aud0; aud1_h <= m_aud1; end if;
		end if;
	end process;
	aud0 <= aud0_h; aud1 <= aud1_h;

	-- ---------------------------------------------------------------- CRC-32
	process(pclk)
	begin
		if rising_edge(pclk) then
			if crc_clr = '1' then
				crc <= (others => '1'); crc_n <= (others => '0'); crc_bad <= '0';
			elsif crc_wr = '1' then
				if unsigned(crc_addr) = crc_n then crc <= crc8(crc, crc_data); crc_n <= crc_n + 1;
				else crc_bad <= '1'; end if;
			end if;
			-- the file is complete at release
			if hold = '0' and hold_q = '1' then crc_l <= not crc; crc_ok <= not crc_bad; end if;
			if hold = '1' and hold_q = '0' then crc_ok <= '0'; end if;
		end if;
	end process;

	-- ---------------------------------------------------------------- engine
	-- the chain buffer: one write port, one registered read port (LUT RAM)
	process(pclk)
	begin
		if rising_edge(pclk) then
			if bw_en = '1' then buf(to_integer(bw_a)) <= bw_d; end if;
			bq <= buf(to_integer(ba));
		end if;
	end process;

	process(pclk)
		variable a: unsigned(15 downto 0);
		variable w: std_logic_vector(7 downto 0);
		variable mine: boolean;
		procedure answer(d: std_logic_vector(7 downto 0)) is
		begin
			creg_ack <= '1'; creg_rdata <= d;
		end;
	begin
		if rising_edge(pclk) then
			creg_ack <= '0';
			realign_r <= '0';
			ram_we <= '0';
			bw_en <= '0';
			hold_q <= hold;
			sig_ok <= '1' when sig = SIGV else '0';
			fr <= engaged or invalid;

			-- session: engages once paused and still; ends when the S3 closes
			-- it or the pause ends (never during a burst)
			if engaged = '0' then
				if want = '1' and pause = '1' and running = '1' and ce_run = '0' then
					qcnt <= qcnt + 1;
					if qcnt = 15 then engaged <= '1'; loaded <= '0'; committed <= '0'; end if;
				else
					qcnt <= (others => '0');
				end if;
			elsif st /= S_BURST and st /= S_PREP and st /= S_DONE and (want = '0' or pause = '0') then
				engaged <= '0';
			end if;

			-- register accesses
			a := unsigned(creg_addr);
			-- (0xD12-0xD1F are a26_video's: the previews)
			mine := (a >= x"0D00" and a <= x"0D5F" and not (a >= x"0D12" and a <= x"0D1F")) or (a >= x"1000" and a <= x"10FF") or (a >= x"2000" and a <= x"287F");
			if creg_req = '1' and mine and pend = '0' then
				if a >= x"1000" and a <= x"10FF" then
					if creg_we = '1' then
						if engaged = '1' and st = S_IDLE then bw_en <= '1'; bw_a <= a(7 downto 0); bw_d <= creg_wdata; end if;
						answer(x"00");
					else
						ba <= a(7 downto 0); pend <= '1'; wait_n <= (others => '0'); st <= S_BRD;
					end if;
				elsif a >= x"2000" then
					if engaged = '1' then
						ram_a <= std_logic_vector(a(11 downto 0));
						if creg_we = '1' then
							ram_d <= creg_wdata; ram_we <= '1'; invalid <= '1'; ramw <= '1';
							answer(x"00");
						else
							pend <= '1'; wait_n <= (others => '0'); st <= S_RRD;
						end if;
					else
						answer(x"00");
					end if;
				else
					case to_integer(a(7 downto 0)) is
					when 16#00# =>
						if creg_we = '1' then want <= creg_wdata(0); end if;
						answer("000" & committed & invalid & sig_ok & (can_run and crc_ok) & engaged);
					when 16#01# => answer(std_logic_vector(to_unsigned(NBITS mod 256, 8)));
					when 16#02# => answer(std_logic_vector(to_unsigned(NBITS / 256, 8)));
					when 16#03# => answer(std_logic_vector(to_unsigned(VERSION, 8)));
					when 16#08# =>
						if creg_we = '1' and engaged = '1' and st = S_IDLE and
						   (creg_wdata = x"01" or creg_wdata = x"02") then
							-- a burst: answered when it is done
							bload <= creg_wdata(1); bj <= 0; ba <= (others => '0'); sb <= x"00";
							-- only a load burst makes a commit possible again after a
							-- RAM write: a save burst checks the chain, not the RAMs
							if creg_wdata(1) = '1' then invalid <= '1'; loaded <= '1'; committed <= '0'; ramw <= '0'; end if;
							pend <= '1'; wait_n <= (others => '0'); st <= S_PREP;
						elsif creg_we = '1' and creg_wdata = x"03" then
							-- commit: a load happened this session, the last burst
							-- left the signature right, no RAM write since
							if engaged = '1' and st = S_IDLE and loaded = '1' and sig_ok = '1' and ramw = '0' then
								invalid <= '0'; committed <= '1'; realign_r <= '1';
							end if;
							answer(x"00");
						else
							answer(x"00");
						end if;
					when 16#0C# => answer(crc_l(7 downto 0));
					when 16#0D# => answer(crc_l(15 downto 8));
					when 16#0E# => answer(crc_l(23 downto 16));
					when 16#0F# => answer(crc_l(31 downto 24));
					when 16#10# => answer("000" & bs_l);
					when 16#11# => answer("0000000" & sc_l);
					when 16#20# to 16#5F# => answer(DESC(to_integer(a(7 downto 0)) - 16#20#));
					when others => answer(x"00");
					end case;
				end if;
			end if;

			case st is
			when S_BRD =>   -- buffer read: ba set, bq two clocks later
				wait_n <= wait_n + 1;
				if wait_n = 1 then answer(bq); pend <= '0'; st <= S_IDLE; end if;
			when S_RRD =>   -- RAM read: address set, data one clock after the RAM sees it
				wait_n <= wait_n + 1;
				if wait_n = 2 then answer(ram_qb); pend <= '0'; st <= S_IDLE; end if;
			when S_PREP =>  -- the buffer's first byte (bq) for a load
				wait_n <= wait_n + 1;
				if wait_n = 3 then bursting <= '1'; st <= S_BURST; end if;
			when S_BURST =>
				-- due and bursting were high in the last clock: the machine
				-- clocks (shifts) on this edge. ss_o is still the bit leaving.
				if due = '1' then
					if bload = '0' then
						w := sb; w(bj mod 8) := m_ss_o;
						if bj mod 8 = 7 or bj = NBITS - 1 then
							bw_en <= '1'; bw_a <= to_unsigned(bj / 8, 8); bw_d <= w; sb <= x"00";
						else
							sb <= w;
						end if;
					end if;
					if bj mod 8 = 7 then ba <= to_unsigned(bj / 8 + 1, 8); end if;
					bj <= bj + 1;
					if bj = NBITS - 1 then bursting <= '0'; wait_n <= (others => '0'); st <= S_DONE; end if;
				end if;
			when S_DONE =>  -- let the signature settle into sig_ok
				wait_n <= wait_n + 1;
				if wait_n = 3 then answer(x"00"); pend <= '0'; bload <= '0'; st <= S_IDLE; end if;
			when S_IDLE => null;
			end case;

			-- a launch starts everything afresh
			if hold = '1' and hold_q = '0' then
				want <= '0'; engaged <= '0'; invalid <= '0'; committed <= '0'; loaded <= '0';
			end if;
		end if;
	end process;
end;
