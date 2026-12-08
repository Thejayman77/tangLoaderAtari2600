-- Save-state proof (docs/STATES.md section 7): shared pieces.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package tb_pkg is
	constant MAXT: integer := 4000000;          -- trace capacity, machine cycles
	subtype tr_t is std_logic_vector(35 downto 0);
	type tr_arr is array (0 to MAXT) of tr_t;
	-- the reference machine's trace, one entry per machine clock: written by
	-- the reference, compared by the machine under test
	shared variable trace: tr_arr;
	-- the inputs at machine cycle k (the same for every machine, so a replay
	-- sees the same inputs): bit 7 the machine's reset, 6 select, 5 start,
	-- 4 p1 fire, 3 down, 2 up, 1 left, 0 right (all active low but reset)
	function inputs(k: integer; force_rst: std_logic) return std_logic_vector;
end package;

package body tb_pkg is
	function inputs(k: integer; force_rst: std_logic) return std_logic_vector is
		variable v: std_logic_vector(7 downto 0) := x"7F";
	begin
		if k < 64 or force_rst = '1' then v(7) := '1'; else v(7) := '0'; end if;
		if (k / 37003) mod 3 = 1 then v(0) := '0'; end if;   -- right
		if (k / 37003) mod 3 = 2 then v(1) := '0'; end if;   -- left
		if (k / 23011) mod 2 = 1 then v(4) := '0'; end if;   -- fire (the test cart plays a tone)
		if (k / 91009) mod 7 = 3 then v(5) := '0'; end if;   -- Game Reset held
		if (k / 70001) mod 9 = 5 then v(6) := '0'; end if;   -- Game Select held
		return v;
	end;
end package body;
