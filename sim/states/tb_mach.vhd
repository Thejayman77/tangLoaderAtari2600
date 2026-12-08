-- Save-state proof: one machine as the core runs it. The upstream machine
-- (A2601top) on a gated clock (mclk = clk while ce, as the core's DQCE), the
-- ROM with its output register and the registered inputs (as a2600_top.v's
-- rom_do and in_m), and the machine-cycle count mc that the inputs follow.
--
-- ROLE 0 records every machine clock's outputs into the trace; ROLE 1
-- compares its own against it (unless nocmp) and stops the simulation on
-- the first difference; ROLE 2 does neither.
--
-- rom_do, the inputs and mc are this bench's stand-ins for the wrapper's
-- registers (on the chain in the core): during a chain burst they hold, or
-- with ldm they take sv_*; the machine's own state goes through the chain.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.tb_pkg.all;

entity tb_mach is
	generic(HEX: string; ROMSZ: integer; BS: integer; SC: std_logic; ROLE: integer);
	port(
		clk:    in std_logic;
		ce:     in std_logic;
		ss_en:  in std_logic;
		ss_i:   in std_logic;
		ss_o:   out std_logic;
		ldm:    in std_logic;
		sv_rom: in std_logic_vector(7 downto 0);
		sv_in:  in std_logic_vector(7 downto 0);
		sv_mc:  in integer;
		rom_do: buffer std_logic_vector(7 downto 0) := x"00";
		inv:    buffer std_logic_vector(7 downto 0) := x"FF";
		mc:     buffer integer := 0;
		frc:    in std_logic;
		nocmp:  in std_logic;
		ssm_we: in std_logic;
		ssm_a:  in std_logic_vector(11 downto 0);
		ssm_d:  in std_logic_vector(7 downto 0);
		ssm_q:  out std_logic_vector(7 downto 0);
		ncmp:   out integer := 0
	);
end;

architecture sim of tb_mach is
	type rom_t is array (0 to 65535) of std_logic_vector(7 downto 0);
	impure function load return rom_t is
		file f: text open read_mode is HEX;
		variable l: line; variable r: rom_t := (others => x"00"); variable v: std_logic_vector(7 downto 0);
	begin
		for i in 0 to ROMSZ - 1 loop readline(f, l); hread(l, v); r(i) := v; end loop;
		return r;
	end;
	constant ROM: rom_t := load;
	signal mclk: std_logic;
	signal rom_a: std_logic_vector(15 downto 0);
	signal vs, hs, hb, vb: std_logic;
	signal colu: std_logic_vector(6 downto 0);
	signal a0, a1: std_logic_vector(3 downto 0);
begin
	mclk <= clk and ce;

	m: entity work.A2601top port map (
		reset => inv(7), clk => mclk, vid_clk => mclk, aud0 => a0, aud1 => a1,
		O_VSYNC => vs, O_HSYNC => hs, O_HBLANK => hb, O_VBLANK => vb, O_VIDEO_R => open, O_VIDEO_G => open, O_VIDEO_B => open, O_COLU => colu,
		p1_l => inv(1), p1_r => inv(0), p1_u => inv(2), p1_d => inv(3), p1_f => inv(4), p1_f2 => '1',
		p2_l => '1', p2_r => '1', p2_u => '1', p2_d => '1', p2_f => '1', p2_f2 => '1',
		f_paddle_ena12 => '0', f_paddle_ena34 => '0',
		p_1 => '1', paddle_1 => x"00", p_2 => '1', paddle_2 => x"00", p_3 => '1', paddle_3 => x"00", p_4 => '1', paddle_4 => x"00",
		p_type => "00", p_start => inv(5), p_select => inv(6), p_color => '1',
		sc => SC, force_bs => std_logic_vector(to_unsigned(BS, 5)), rom_a => rom_a, rom_do => rom_do,
		rom_size => std_logic_vector(to_unsigned(ROMSZ, 17)),
		pause => '0', pal => '0', p_dif => "11", decomb => '0',
		ss_en => ss_en, ss_i => ss_i, ss_o => ss_o,
		ssm_clk => clk, ssm_we => ssm_we, ssm_a => ssm_a, ssm_d => ssm_d, ssm_q => ssm_q);

	process(mclk)
		variable t: tr_t; variable k: integer; variable l: line;
	begin
		if rising_edge(mclk) then
			if ss_en = '1' then
				if ldm = '1' then rom_do <= sv_rom; inv <= sv_in; mc <= sv_mc; end if;
			else
				k := mc + 1;
				mc <= k;
				inv <= inputs(k, frc);
				rom_do <= ROM(to_integer(unsigned(rom_a)));
				-- what the machine shows at this clock: its bus address, picture and sound
				t := rom_a & colu & vs & hs & hb & vb & a0 & a1 & '0';
				if ROLE = 0 and k <= MAXT then
					trace(k) := t;
				elsif ROLE = 1 and nocmp = '0' and k <= MAXT then
					ncmp <= ncmp + 1;
					if trace(k) /= t then
						write(l, "FAIL: machine cycle " & integer'image(k) & ": reference " & to_hstring(trace(k)) & ", this machine " & to_hstring(t));
						writeline(output, l);
						std.env.finish;
					end if;
				end if;
			end if;
		end if;
	end process;
end;
