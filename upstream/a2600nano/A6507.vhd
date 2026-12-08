-- Modified by JSJ Designs LLC for tangLoader, 2026-11-27 through 2026-11-28.
-- Changes include platform integration/save-state support; see
-- upstream/a2600nano/PROVENANCE.md and docs/STATES.md for per-file details.
-- Modification notice recorded 2026-12-06. Original notices retained.

-- A6500 - 6502 CPU and variants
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
use ieee.numeric_std.ALL;    

--use work.types.all;

entity A6507 is 
    port(clk: in std_logic;       
         clk_en: in std_logic;
         rst: in std_logic;
         rdy: in std_logic;
         d: inout std_logic_vector(7 downto 0);
         ad: out std_logic_vector(12 downto 0);
         r: out std_logic;
         ss_en: in std_logic; -- tangLoader: save-state chain (docs/STATES.md)
         ss_i: in std_logic;
         ss_o: out std_logic);
end A6507;

architecture arch of A6507 is

    signal ad_full: unsigned(23 downto 0);
    signal cpuDi: std_logic_vector(7 downto 0);
    signal cpuDo: unsigned(7 downto 0);
    signal cpuWe: std_logic;
	signal cpuWe_n: std_logic;
	signal cpu_en: std_logic;

begin

    ad <= std_logic_vector(ad_full(12 downto 0));
    cpu_en <= clk_en and (rdy or cpuWe);
    r <= not cpuWe;
	cpuWe <= not cpuWe_n;
    
    cpuDi <= d when cpuWe = '0' else std_logic_vector(cpuDo);
    d <= std_logic_vector(cpuDo) when cpuWe = '1' else "ZZZZZZZZ";

	cpu: entity work.t65
	port map (
		Mode => "00",
		BCD_en => '1', -- tangLoader: every port connected (Gowin, docs/STATES.md 11.1a)
		Res_n => not rst,
		Enable => cpu_en, -- tangLoader: clk_en and (rdy or cpuWe), upstream's commented-out form: through T65's own Rdy input the CPU never stalled on hardware (WSYNC did nothing)
		Clk => clk,
		Rdy => rdy,--'1',
		Abort_n => '1',
		IRQ_n => '1',
		NMI_n => '1',
		SO_n => '1',
		R_W_n => cpuWe_n,
		unsigned(A) => ad_full,
		DI => cpuDi,
		unsigned(DO) => cpuDo,
		ss_en => ss_en,
		ss_i => ss_i,
		ss_o => ss_o
	);

end arch;
