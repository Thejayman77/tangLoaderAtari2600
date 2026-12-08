-- Modified by JSJ Designs LLC for tangLoader, 2026-11-27 through 2026-11-28.
-- Changes include platform integration/save-state support; see
-- upstream/a2600nano/PROVENANCE.md and docs/STATES.md for per-file details.
-- Modification notice recorded 2026-12-06. Original notices retained.

-- A6532 RAM-I/O-Timer (RIOT)
-- Copyright 2006, 2010 Retromaster
--
--  This file is part of A2601.
--
--  A2601 is free software: you can redistribute it and/or modify
--  it under the terms of the GNU General Public License as published by
--  the Free Software Foundation, either version 3 of the License,
--  or any later version.
--
--  A2601 is distributed in the hope that it will be useful,
--  but WITHOUT ANY WARRANTY; without even the implied warranty of
--  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
--  GNU General Public License for more details.
--
--  You should have received a copy of the GNU General Public License
--  along with A2601.  If not, see <http://www.gnu.org/licenses/>.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- tangLoader: save states (docs/STATES.md). Port A is the machine's, as
-- upstream. Port B (b_*) is the save-state session's, on its own clock, used
-- only while the machine is stopped. The memory itself is ramx8_mem, a
-- dual-clock block RAM: src/ramx8_mem.v for the FPGA build (Gowin's VHDL
-- synthesis does not infer a RAM written from two clocked processes),
-- sim/ramx8_mem.vhd for simulation, the same behaviour. The output register
-- d_out is on the chain: the RAM keeps its own registered output (so it
-- stays block RAM), and after a chain burst d_out comes from dsh, the
-- chain's copy, until port A's next read (ovr).
entity ramx8 is
    generic(addr_width : integer := 7);
    port(clk: in std_logic;
         r: in std_logic;
         d_in: in std_logic_vector(7 downto 0);
         d_out: out std_logic_vector(7 downto 0);
         a: in std_logic_vector(addr_width - 1 downto 0);
         ss_en: in std_logic;
         ss_i: in std_logic;
         ss_o: out std_logic;
         b_clk: in std_logic;
         b_we: in std_logic;
         b_a: in std_logic_vector(addr_width - 1 downto 0);
         b_d: in std_logic_vector(7 downto 0);
         b_q: out std_logic_vector(7 downto 0));
end ramx8;

architecture arch of ramx8 is
    component ramx8_mem is
        generic(AW : integer := 7);
        port(clka: in std_logic;
             cea: in std_logic;
             wea: in std_logic;
             aa: in std_logic_vector(AW - 1 downto 0);
             da: in std_logic_vector(7 downto 0);
             qa: out std_logic_vector(7 downto 0);
             clkb: in std_logic;
             web: in std_logic;
             ab: in std_logic_vector(AW - 1 downto 0);
             db: in std_logic_vector(7 downto 0);
             qb: out std_logic_vector(7 downto 0));
    end component;
    signal ram_q: std_logic_vector(7 downto 0);
    signal dsh: std_logic_vector(7 downto 0);
    signal ovr: std_logic := '0';
    signal d_eff: std_logic_vector(7 downto 0);
    signal cea, wea: std_logic;
begin

    -- port A as upstream (r = '1' reads into the output register, else
    -- writes), held while the chain shifts
    cea <= not ss_en;
    wea <= not r;
    mem: ramx8_mem generic map(AW => addr_width)
        port map(clka => clk, cea => cea, wea => wea, aa => a, da => d_in, qa => ram_q,
                 clkb => b_clk, web => b_we, ab => b_a, db => b_d, qb => b_q);

    process (clk)
    begin
        if (clk'event and clk = '1') then
            if ss_en = '1' then
                dsh <= ss_i & d_eff(7 downto 1);
                ovr <= '1';
            elsif r = '1' then
                ovr <= '0';
            end if;
        end if;
    end process;

    d_eff <= dsh when ovr = '1' else ram_q;
    d_out <= d_eff;
    ss_o <= d_eff(0);

end arch;

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity A6532 is
    port(clk: in std_logic;
         ph2_en: in std_logic;
         r: in std_logic;
         rs: in std_logic;
         cs: in std_logic;
         irq: out std_logic;
         d: inout std_logic_vector(7 downto 0) := "ZZZZZZZZ";
         pa: in std_logic_vector(7 downto 0); -- tangLoader: in (the drivers are commented out upstream)
         pb: in std_logic_vector(7 downto 0); -- tangLoader: in (the drivers are commented out upstream)
         pa7: in std_logic;
         a: in std_logic_vector(6 downto 0);
         ss_en: in std_logic; -- tangLoader: save-state chain and RAM port B (docs/STATES.md)
         ss_i: in std_logic;
         ss_o: out std_logic;
         b_clk: in std_logic;
         b_we: in std_logic;
         b_a: in std_logic_vector(6 downto 0);
         b_d: in std_logic_vector(7 downto 0);
         b_q: out std_logic_vector(7 downto 0));
end A6532;

architecture arch of A6532 is

    signal pa_reg: std_logic_vector(7 downto 0) := "00000000";
    signal pb_reg: std_logic_vector(7 downto 0) := "00000000";
    signal pa_ddr: std_logic_vector(7 downto 0) := "00000000";
    signal pb_ddr: std_logic_vector(7 downto 0) := "00000000";
    signal pa_in: std_logic_vector(7 downto 0);
    signal pb_in: std_logic_vector(7 downto 0);

    signal timer: std_logic_vector(7 downto 0) := "00000000";
    signal timer_write: std_logic;
    signal timer_read: std_logic;
    signal timer_intr: std_logic := '0';
    signal timer_intvl: std_logic_vector(1 downto 0) := "11";
    signal timer_dvdr: std_logic_vector(10 downto 0) := "00000000001";
    signal timer_inc: std_logic;
    signal timer_irq_en: std_logic := '0';

    signal edge_pol: std_logic := '0';
    signal edge_irq_en: std_logic := '0';
    signal edge_intr_lo: std_logic := '0';
    signal edge_intr_hi: std_logic := '0';
    signal edge_intr: std_logic;

    signal intr_read: std_logic;

    signal ram_d_out: std_logic_vector(7 downto 0);
    signal ram_r: std_logic;

    signal r1, r2: std_logic; -- tangLoader: save-state chain

begin

    io: for i in 0 to 7 generate
        -- TEMPORARY FIX
        --pa(i) <= pa_reg(i) when pa_ddr(i) = '1' else 'Z';
        --pb(i) <= pb_reg(i) when pb_ddr(i) = '1' else 'Z';
        -- pa(i) <= 'Z'; -- tangLoader: pa is an input
        -- pb(i) <= 'Z'; -- tangLoader: pb is an input
        pa_in(i) <= pa(i);
        pb_in(i) <= pb(i) when pb_ddr(i) = '0' else pb_reg(i);
    end generate;

ram: entity work.ramx8 port map(clk => clk, r => ram_r, d_in => d, d_out => ram_d_out, a => a,
    ss_en => ss_en, ss_i => r2, ss_o => ss_o, b_clk => b_clk, b_we => b_we, b_a => b_a, b_d => b_d, b_q => b_q);

    ram_r <= (not rs and r) or rs or not cs;

    timer_write <= (not r) and rs and a(2) and a(4) and cs;
    timer_read <= r and rs and a(2) and (not a(0)) and cs;
    intr_read <=  r and rs and a(0) and a(2) and cs;

    irq <= not ((timer_intr and timer_irq_en) or (edge_intr and edge_irq_en));
    edge_intr <= edge_intr_lo when edge_pol = '0' else edge_intr_hi;

    process(clk, ph2_en, cs, r, rs, a, ram_d_out, pa_in, pa_ddr, pb_in, pb_ddr, timer, timer_intr, edge_intr)
    begin
        if r = '1' then
            if (cs = '0') then
                d <= "ZZZZZZZZ";
            elsif rs = '0' then
                d <= ram_d_out;
            elsif a(2) = '0' then
                case a(1 downto 0) is
                    when "00" =>
                        d <= pa_in;
                    when "01" =>
                        d <= pa_ddr;
                    when "10" =>
                        d <= pb_in;
                    when "11" =>
                        d <= pb_ddr;
                    when others =>
                        null;
                end case;
            elsif a(0) = '0' then
                d <= timer;
            elsif a(0) = '1' then
                d <= timer_intr & edge_intr & "000000";
            else
                d <= "--------";
            end if;
        else
            d <= "ZZZZZZZZ";
        end if;
    end process;

    -- tangLoader: the register writes of the process above, split off as
    -- their own process (same condition: r not '1', cs, ph2_en) for the
    -- save-state chain
    process(clk)
        variable ssv: std_logic_vector(26 downto 0);
    begin
        if (clk'event and clk = '1') then
            if ss_en = '1' then -- tangLoader: save-state chain, shift
                ssv := ss_i & pa_ddr & pb_reg & pb_ddr & edge_pol & edge_irq_en;
                pa_ddr <= ssv(26 downto 19);
                pb_reg <= ssv(18 downto 11);
                pb_ddr <= ssv(10 downto 3);
                edge_pol <= ssv(2);
                edge_irq_en <= ssv(1);
            elsif r /= '1' and cs = '1' and ph2_en = '1' then
                if (rs = '1') then
                    if a(2) = '0' then
                        case a(1 downto 0) is
                            when "00" =>
                                --pa_reg <= d;
                            when "01" =>
                                pa_ddr <= d;
                            when "10" =>
                                pb_reg <= d;
                            when "11" =>
                                pb_ddr <= d;
                            when others =>
                                null;
                        end case;
                    elsif a(4) = '0' then
                        edge_pol <= a(0);
                        edge_irq_en <= a(1);
                    end if;
                end if;
            end if;
        end if;
    end process;
    r1 <= edge_irq_en;

    process(pa7, intr_read)
    begin
        if (intr_read = '1') then
            edge_intr_lo <= '0';
        elsif (pa7'event and pa7 = '1') then
            edge_intr_lo <= '1';
        end if;

        if (intr_read = '1') then
            edge_intr_hi <= '0';
        elsif (pa7'event and pa7 = '0') then
            edge_intr_hi <= '1';
        end if;
    end process;

    with timer_intvl select timer_inc <=
        timer_dvdr(0) when "00",
        timer_dvdr(3) when "01",
        timer_dvdr(6) when "10",
        timer_dvdr(10) when "11",
        '-' when others;

    process(clk, ph2_en)
        variable ssv: std_logic_vector(23 downto 0);
    begin
        if (clk'event and clk = '1') then
          if ss_en = '1' then -- tangLoader: save-state chain, shift
            ssv := r1 & timer & timer_intvl & timer_dvdr & timer_irq_en & timer_intr;
            timer <= ssv(23 downto 16);
            timer_intvl <= ssv(15 downto 14);
            timer_dvdr <= ssv(13 downto 3);
            timer_irq_en <= ssv(2);
            timer_intr <= ssv(1);
          elsif ph2_en = '1' then
            if (timer_inc = '1') then
                timer_dvdr <= "00000000001";
            else
                timer_dvdr <= timer_dvdr + 1;
            end if;

            if (timer_write = '1') then
                timer <= d - 1;
                timer_intvl <= a(1 downto 0);
                timer_irq_en <= a(3);
                timer_dvdr <= "00000000001";
            elsif (timer_intr = '0') then
                timer <= timer - timer_inc;
            elsif (not (timer = X"00")) then
                timer <= timer - 1;
            end if;

            if (timer = X"00" and timer_inc = '1' and timer_intr = '0' and timer_write = '0') then
                timer_intr <= '1';
            elsif (timer_read = '1' or timer_write = '1') then
                timer_intr <= '0';
            end if;
          end if;
        end if;
    end process;
    r2 <= timer_intr;

end arch;
