-- The machine's RAMs (upstream ramx8, A6532.vhd) for simulation: the same
-- behaviour as src/ramx8_mem.v, which the FPGA build uses.
-- Port A: the machine's (when cea: wea writes, else reads into qa).
-- Port B: the save-state session's (web writes, else reads into qb).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ramx8_mem is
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
end;

architecture sim of ramx8_mem is
    type ram_type is array (0 to 2**AW - 1) of std_logic_vector(7 downto 0);
    shared variable ram: ram_type;
begin
    process (clka) begin
        if rising_edge(clka) then
            if cea = '1' then
                if wea = '1' then ram(to_integer(unsigned(aa))) := da;
                else qa <= ram(to_integer(unsigned(aa))); end if;
            end if;
        end if;
    end process;
    process (clkb) begin
        if rising_edge(clkb) then
            if web = '1' then ram(to_integer(unsigned(ab))) := db;
            else qb <= ram(to_integer(unsigned(ab))); end if;
        end if;
    end process;
end;
