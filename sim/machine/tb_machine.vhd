library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_machine is end;
architecture sim of tb_machine is
	signal clk: std_logic := '0';
	signal reset: std_logic := '1';
	type rom_t is array (0 to 4095) of std_logic_vector(7 downto 0);
	impure function load return rom_t is
		file f: text open read_mode is "test.hex";
		variable l: line; variable r: rom_t; variable v: std_logic_vector(7 downto 0);
	begin
		for i in 0 to 4095 loop readline(f, l); hread(l, v); r(i) := v; end loop;
		return r;
	end;
	signal rom: rom_t := load;
	signal rom_a: std_logic_vector(15 downto 0);
	signal rom_do: std_logic_vector(7 downto 0) := x"00";
	signal vs, hs, hb, vb: std_logic;
	signal colu: std_logic_vector(6 downto 0);
	signal a0, a1: std_logic_vector(3 downto 0);
	signal r8, g8, b8: std_logic_vector(7 downto 0);
begin
	clk <= not clk after 1 ns;
	process(clk) begin if rising_edge(clk) then rom_do <= rom(to_integer(unsigned(rom_a(11 downto 0)))); end if; end process;
	m: entity work.A2601top port map (
		reset => reset, clk => clk, vid_clk => clk, aud0 => a0, aud1 => a1,
		O_VSYNC => vs, O_HSYNC => hs, O_HBLANK => hb, O_VBLANK => vb, O_VIDEO_R => r8, O_VIDEO_G => g8, O_VIDEO_B => b8, O_COLU => colu,
		p1_l => '1', p1_r => '1', p1_u => '1', p1_d => '1', p1_f => '1', p1_f2 => '1',
		p2_l => '1', p2_r => '1', p2_u => '1', p2_d => '1', p2_f => '1', p2_f2 => '1',
		f_paddle_ena12 => '0', f_paddle_ena34 => '0',
		p_1 => '1', paddle_1 => x"00", p_2 => '1', paddle_2 => x"00", p_3 => '1', paddle_3 => x"00", p_4 => '1', paddle_4 => x"00",
		p_type => "00", p_start => '1', p_select => '1', p_color => '1',
		sc => '0', force_bs => "00000", rom_a => rom_a, rom_do => rom_do, rom_size => std_logic_vector(to_unsigned(4096, 17)),
		pause => '0', pal => '0', p_dif => "11", decomb => '0',
		ss_en => '0', ss_i => '0', ss_o => open,
		ssm_clk => clk, ssm_we => '0', ssm_a => x"000", ssm_d => x"00", ssm_q => open);
	process begin wait for 130 ns; reset <= '0'; wait; end process;
	process(clk)
		variable cyc, lines, frames: integer := 0; variable la: std_logic_vector(15 downto 0) := x"FFFF";
		variable vsq, hsq: std_logic := '0'; variable l: line;
	begin
		if rising_edge(clk) then
			cyc := cyc + 1;
			if rom_a /= la and cyc < 0 then
				write(l, integer'image(cyc) & ": rom_a " & to_hstring(rom_a) & " d " & to_hstring(rom_do)); writeline(output, l);
			end if;
			la := rom_a;
			if hs = '1' and hsq = '0' then lines := lines + 1; end if;
			if vs = '1' and vsq = '0' then
				write(l, "frame " & integer'image(frames) & ": " & integer'image(lines) & " lines"); writeline(output, l);
				frames := frames + 1; lines := 0;
				if frames = 6 then std.env.finish; end if;
			end if;
			vsq := vs; hsq := hs;
			if cyc = 3000000 then write(l, string'("TIMEOUT")); writeline(output, l); std.env.finish; end if;
		end if;
	end process;
end;
