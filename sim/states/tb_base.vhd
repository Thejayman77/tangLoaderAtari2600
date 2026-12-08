-- Baseline (docs/STATES.md section 7): the machine from before the save-state
-- chain (library orig, commit c4bbf71) and the current one with the chain
-- held off, side by side on one clock, same cartridge, same inputs: every
-- machine clock's bus address, colour, syncs, blanks and sound must match.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.tb_pkg.all;
library orig;

entity tb_base is
	generic(HEX: string := "test.hex"; ROMSZ: integer := 4096; BS: integer := 0; MAXC: integer := 600000);
end;

architecture sim of tb_base is
	type rom_t is array (0 to 65535) of std_logic_vector(7 downto 0);
	impure function load return rom_t is
		file f: text open read_mode is HEX;
		variable l: line; variable r: rom_t := (others => x"00"); variable v: std_logic_vector(7 downto 0);
	begin
		for i in 0 to ROMSZ - 1 loop readline(f, l); hread(l, v); r(i) := v; end loop;
		return r;
	end;
	constant ROM: rom_t := load;
	signal clk: std_logic := '0';
	signal k: integer := 0;
	signal inv: std_logic_vector(7 downto 0) := x"FF";
	type v16_2 is array (0 to 1) of std_logic_vector(15 downto 0);
	type v8_2 is array (0 to 1) of std_logic_vector(7 downto 0);
	type v7_2 is array (0 to 1) of std_logic_vector(6 downto 0);
	type v4_2 is array (0 to 1) of std_logic_vector(3 downto 0);
	type sl_2 is array (0 to 1) of std_logic;
	signal rom_a: v16_2; signal rom_do: v8_2 := (others => x"00"); signal colu: v7_2;
	signal a0, a1: v4_2; signal vs, hs, hb, vb: sl_2;
begin
	clk <= not clk after 1 ns;

	mo: entity orig.A2601top port map (
		reset => inv(7), clk => clk, vid_clk => clk, aud0 => a0(0), aud1 => a1(0),
		O_VSYNC => vs(0), O_HSYNC => hs(0), O_HBLANK => hb(0), O_VBLANK => vb(0), O_VIDEO_R => open, O_VIDEO_G => open, O_VIDEO_B => open, O_COLU => colu(0),
		p1_l => inv(1), p1_r => inv(0), p1_u => inv(2), p1_d => inv(3), p1_f => inv(4), p1_f2 => '1',
		p2_l => '1', p2_r => '1', p2_u => '1', p2_d => '1', p2_f => '1', p2_f2 => '1',
		f_paddle_ena12 => '0', f_paddle_ena34 => '0',
		p_1 => '1', paddle_1 => x"00", p_2 => '1', paddle_2 => x"00", p_3 => '1', paddle_3 => x"00", p_4 => '1', paddle_4 => x"00",
		p_type => "00", p_start => inv(5), p_select => inv(6), p_color => '1',
		sc => '0', force_bs => std_logic_vector(to_unsigned(BS, 5)), rom_a => rom_a(0), rom_do => rom_do(0),
		rom_size => std_logic_vector(to_unsigned(ROMSZ, 17)), pause => '0', pal => '0', p_dif => "11", decomb => '0');

	mn: entity work.A2601top port map (
		reset => inv(7), clk => clk, vid_clk => clk, aud0 => a0(1), aud1 => a1(1),
		O_VSYNC => vs(1), O_HSYNC => hs(1), O_HBLANK => hb(1), O_VBLANK => vb(1), O_VIDEO_R => open, O_VIDEO_G => open, O_VIDEO_B => open, O_COLU => colu(1),
		p1_l => inv(1), p1_r => inv(0), p1_u => inv(2), p1_d => inv(3), p1_f => inv(4), p1_f2 => '1',
		p2_l => '1', p2_r => '1', p2_u => '1', p2_d => '1', p2_f => '1', p2_f2 => '1',
		f_paddle_ena12 => '0', f_paddle_ena34 => '0',
		p_1 => '1', paddle_1 => x"00", p_2 => '1', paddle_2 => x"00", p_3 => '1', paddle_3 => x"00", p_4 => '1', paddle_4 => x"00",
		p_type => "00", p_start => inv(5), p_select => inv(6), p_color => '1',
		sc => '0', force_bs => std_logic_vector(to_unsigned(BS, 5)), rom_a => rom_a(1), rom_do => rom_do(1),
		rom_size => std_logic_vector(to_unsigned(ROMSZ, 17)), pause => '0', pal => '0', p_dif => "11", decomb => '0',
		ss_en => '0', ss_i => '0', ss_o => open, ssm_clk => clk, ssm_we => '0', ssm_a => x"000", ssm_d => x"00", ssm_q => open);

	process(clk)
		variable t0, t1: std_logic_vector(35 downto 0); variable l: line; variable n: integer;
	begin
		if rising_edge(clk) then
			n := k + 1; k <= n;
			inv <= inputs(n, '0');
			rom_do(0) <= ROM(to_integer(unsigned(rom_a(0))));
			rom_do(1) <= ROM(to_integer(unsigned(rom_a(1))));
			t0 := rom_a(0) & colu(0) & vs(0) & hs(0) & hb(0) & vb(0) & a0(0) & a1(0) & '0';
			t1 := rom_a(1) & colu(1) & vs(1) & hs(1) & hb(1) & vb(1) & a0(1) & a1(1) & '0';
			if t0 /= t1 then
				write(l, "FAIL: machine cycle " & integer'image(n) & ": before the chain " & to_hstring(t0) & ", now " & to_hstring(t1));
				writeline(output, l); std.env.finish;
			end if;
			if n = MAXC then
				write(l, "machine cycles " & integer'image(MAXC) & " identical"); writeline(output, l);
				write(l, string'("PASS")); writeline(output, l); std.env.finish;
			end if;
		end if;
	end process;
end;
