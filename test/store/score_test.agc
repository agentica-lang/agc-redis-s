import Score from "../../src/store/score"
import Prop from "pkg/prop/prop"

def shown(word: String) -> String
  case Score.parse(word.bytes)
    none -> "ERR"
    some(x) -> Score.text(x).decode("latin-1").unwrap!
  end
end

# Every expected text is what Redis 8.4 answered to ZSCORE after a ZADD of the
# word ("ERR": ERR value is not a valid float). Integers up to 2^62 print whole,
# the rest in fpconv's form: plain up to 7 zeros past the digits, then
# exponents. One known difference stays: Redis's Grisu2 digits are not always
# the shortest (1.51834e+21 prints as 1518339999999999900000 there; this prints
# the first). One row is not a ZSCORE: -0 reads as -0 and prints so, as ZADD
# INCR answers it, though the stored score is 0 (store/zsets.agc).
def test_scores_read_and_print_as_redis() -> Result[Void]
  cases = [
    ["0.1", "0.1"],
    ["-0", "-0"],
    ["3", "3"],
    ["1e17", "100000000000000000"],
    ["4.6e18", "4600000000000000000"],
    ["4.7e18", "4.7e+18"],
    ["1e19", "1e+19"],
    ["12345678901234567e7", "123456789012345670000000"],
    ["75955e22", "7.5955e+26"],
    ["123456789012345678", "123456789012345680"],
    ["1e-5", "0.00001"],
    ["1e-6", "0.000001"],
    ["1e-7", "1e-7"],
    ["1.5e-6", "1.5e-6"],
    ["0.000001234", "1.234e-6"],
    ["1.2345678901234567e25", "1.2345678901234566e+25"],
    ["0.30000000000000004", "0.30000000000000004"],
    ["-2.5e-7", "-2.5e-7"],
    ["1.7976931348623157e308", "1.7976931348623157e+308"],
    ["5e-324", "5e-324"],
    ["12345.678", "12345.678"],
    ["0x10", "16"],
    ["0X1p4", "16"],
    ["0x.8p1", "1"],
    ["-0x1p-2", "-0.25"],
    ["infinity", "inf"],
    ["+inf", "inf"],
    ["-INF", "-inf"],
    [".5", "0.5"],
    ["5.", "5"],
    ["+5", "5"],
    ["1e000001", "10"],
    ["1e-000001", "0.1"],
    ["0x0000000000000000000001p0", "1"],
    ["0x1#{List.repeat("0", 300).join("")}p-1200", "1"],
    ["1e400", "ERR"],
    ["-1e400", "ERR"],
    ["1e-400", "ERR"],
    [" 1", "ERR"],
    ["1 ", "ERR"],
    ["1_0", "ERR"],
    ["", "ERR"],
    ["nan", "ERR"],
    ["0x", "ERR"],
    ["1e", "ERR"],
    ["-", "ERR"],
    [".", "ERR"],
  ]

  Test.eq(cases.map do |row| "#{row[0]} #{shown(row[0])}" end, cases.map do |row| "#{row[0]} #{row[1]}" end)
end

# A range bound reads as Redis 8 reads it (fast_float): an empty text is 0, an
# overflow is inf, no hex and no space.
def test_bounds() -> Result[Void]
  shown = ["", "+1", "+inf", "Infinity", "1e400", "1e-400", "(.5", "0x10", " 1", "1e", "+", "nan"].map do |word|
    case Score.bound(word.bytes)
      none -> "ERR"
      some(x) -> Score.text(x).decode("latin-1").unwrap!
    end
  end

  Test.eq(shown, ["0", "1", "inf", "inf", "inf", "0", "ERR", "ERR", "ERR", "ERR", "ERR", "ERR"])
end

# A printed score reads back as the same double: n / d for random n and powers
# of ten d. 300 runs: it fails at 3000 (the step limit).
def test_text_reads_back() -> Result[Void]
  pairs = Prop.pair(Prop.int(-1_000_000_000, 1_000_000_000), Prop.int(0, 30))
  Prop.check(pairs, Prop.Config(runs: 300)) do |pair|
    x = pair.first.to_f / "1e#{pair.second}".to_f!
    back = Score.parse(Score.text(x))
    Prop.eq(back == some(x), true)
  end
end
