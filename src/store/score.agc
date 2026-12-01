## The scores of sorted sets as Redis 8 reads and prints them. A score is a
## double. ZADD and ZINCRBY read it with `strtod` (`getDoubleFromObject`): a
## decimal or hex number, or `inf`. A range bound (ZCOUNT, ZRANGEBYSCORE) is
## read by `fast_float`: no hex, and an empty text is 0. A reply prints the
## score as `addReplyDouble` does: an integer when it is one and fits in half a
## `long long`, else the shortest digits that read back (`fpconv_dtoa`).

## A score range (a `Span`): `min` and `max`, each left out when `open`.
struct Span
  min: Float
  min_open: Bool
  max: Float
  max_open: Bool
end

## The text of a number, cut in parts: `whole` and `fraction` are digits and
## `power` the exponent written after `e` (or `p` for hex).
struct Parts
  negative: Bool
  whole: String
  fraction: String
  power: Int
end

def infinity() -> Float = 1.0e308 * 10.0

def nan?(x: Float) -> Bool = x != x

## The score of a ZADD or ZINCRBY argument, or none: empty, a space first, not
## all number, NaN, an overflow, or a non-zero number that rounds to 0.
def parse(text: Bytes) -> Optional[Float]
  word = text.decode("latin-1").unwrap!
  return none if word.empty?

  negative = word.start_with?("-")
  body = unsigned(word)
  return some(signed(negative, infinity())) if infinite_word?(body)

  value = hex_or_decimal(negative, body)
  case value
    none -> none
    some(x) ->
      return none if x == infinity() or x == 0.0 - infinity()
      return none if x == 0.0 and has_digit?(body)

      some(x)
  end
end

## A bound of a score range, with `(` first for an open one; none when it is no
## number (`ERR min or max is not a float`).
def bound(text: Bytes) -> Optional[Float]
  word = text.decode("latin-1").unwrap!
  return some(0.0) if word.empty?

  negative = word.start_with?("-")
  body = unsigned(word)
  return some(signed(negative, infinity())) if infinite_word?(body)

  case decimal_parts(negative, body)
    none -> none
    some(parts) -> some(decimal_value(parts))
  end
end

## The span of two bound arguments, or none when either is no number.
def span(min: Bytes, max: Bytes) -> Optional[Span]
  min_open = open?(min)
  max_open = open?(max)
  low = bound(after_paren(min))
  high = bound(after_paren(max))
  return none if low.none? or high.none?

  some(Span(min: low.unwrap!, min_open: min_open, max: high.unwrap!, max_open: max_open))
end

## True when `x` is at or above the bottom of the range.
def above_min?(span: Span, x: Float) -> Bool
  return x > span.min if span.min_open

  x >= span.min
end

## True when `x` is at or below the top of the range.
def below_max?(span: Span, x: Float) -> Bool
  return x < span.max if span.max_open

  x <= span.max
end

## The text of a score in a reply.
def text(x: Float) -> Bytes
  return "inf".bytes if x == infinity()
  return "-inf".bytes if x == 0.0 - infinity()
  return "-0".bytes if x == 0.0 and x.to_s.start_with?("-")
  return "0".bytes if x == 0.0
  return "#{x.floor}".bytes if x.abs <= 4611686018427387904.0 and x.floor.to_f == x

  shortest(x).bytes
end

private

def unsigned(word: String) -> String
  return word.slice(1, word.length - 1) if word.start_with?("-") or word.start_with?("+")

  word
end

def signed(negative: Bool, x: Float) -> Float
  return 0.0 - x if negative

  x
end

def infinite_word?(body: String) -> Bool = ["inf", "infinity"].include?(body.downcase)

def open?(text: Bytes) -> Bool = not text.empty? and text[0] == "(".code

def after_paren(text: Bytes) -> Bytes
  return text.slice(1, text.size - 1) if open?(text)

  text
end

def has_digit?(body: String) -> Bool
  hex = body.downcase.start_with?("0x")
  digits = body
  if hex
    digits = body.slice(2, body.length - 2)
  end

  ends = ["e", "E"]
  if hex
    ends = ["p", "P"]
  end

  for i in 0...digits.length
    c = digits.at(i)
    break if ends.include?(c)

    return true if hex_digit(c) > 0
  end

  false
end

def hex_or_decimal(negative: Bool, body: String) -> Optional[Float]
  return hex_value(negative, body.slice(2, body.length - 2)) if body.downcase.start_with?("0x")

  case decimal_parts(negative, body)
    none -> none
    some(parts) -> some(decimal_value(parts))
  end
end

# Digits, an optional `.` and digits (one digit at least in all), then an
# optional exponent `e` with a sign and one digit at least.
def decimal_parts(negative: Bool, body: String) -> Optional[Parts]
  whole = digits_from(body, 0, 10)
  at = whole.length
  fraction = ""
  if at < body.length and body.at(at) == "."
    fraction = digits_from(body, at + 1, 10)
    at = at + 1 + fraction.length
  end

  return none if whole.empty? and fraction.empty?

  power = exponent_at(body, at, "e")
  return none if power.none?

  some(Parts(negative: negative, whole: whole, fraction: fraction, power: power.unwrap!))
end

# A number in `Float.to_f` form: the reader of the VM rounds it once, as
# `strtod` does. An exponent past what a double holds still gives 0 or inf.
def decimal_value(parts: Parts) -> Float
  sign = ""
  if parts.negative
    sign = "-"
  end

  power = parts.power.clamp(-99999, 99999)
  "#{sign}#{or_zero(parts.whole)}.#{or_zero(parts.fraction)}e#{power}".to_f!
end

# A hex float, `strtod`'s form: hex digits, an optional `.`, then an optional
# binary exponent `p`. The mantissa keeps its first 57 bits or so, so a
# mantissa of more than 53 bits may round otherwise than `strtod` does.
def hex_value(negative: Bool, body: String) -> Optional[Float]
  whole = digits_from(body, 0, 16)
  at = whole.length
  fraction = ""
  if at < body.length and body.at(at) == "."
    fraction = digits_from(body, at + 1, 16)
    at = at + 1 + fraction.length
  end

  return none if whole.empty? and fraction.empty?

  power = exponent_at(body, at, "p")
  return none if power.none?

  # Past 2^56 a digit only moves the binary point: it is dropped and counted.
  mantissa = 0.0
  shift = power.unwrap! - 4 * fraction.length
  for c in "#{whole}#{fraction}".split("")
    if mantissa < 72057594037927936.0
      mantissa = mantissa * 16.0 + hex_digit(c).to_f
    else
      shift = shift + 4
    end
  end

  some(signed(negative, scaled(mantissa, shift)))
end

# `x` times 2 to the `power`, one exact step at a time until it is 0 or inf.
def scaled(x: Float, power: Int) -> Float
  result = x
  steps = power.abs.clamp(0, 2200)
  for _ in 0...steps
    break if result == 0.0 or result == infinity()

    if power > 0
      result = result * 2.0
    else
      result = result * 0.5
    end
  end

  result
end

# The exponent at `at`: 0 when the text ends there, none when anything but a
# whole exponent follows.
def exponent_at(body: String, at: Int, mark: String) -> Optional[Int]
  return some(0) if at == body.length
  return none if body.at(at).downcase != mark

  rest = unsigned(body.slice(at + 1, body.length - at - 1))
  digits = digits_from(rest, 0, 10)
  return none if digits.empty? or digits.length != rest.length

  # Leading zeros do not count, and more than 5 digits is past any double.
  significant = digits
  while significant.length > 1 and significant.start_with?("0")
    significant = significant.slice(1, significant.length - 1)
  end

  value = 99999
  if significant.length <= 5
    value = significant.to_i!
  end

  return some(0 - value) if body.slice(at + 1, 1) == "-"

  some(value)
end

# The digits of `base` from `from` on.
def digits_from(body: String, from: Int, base: Int) -> String
  at = from
  while at < body.length and hex_digit(body.at(at)) >= 0 and hex_digit(body.at(at)) < base
    at = at + 1
  end

  body.slice(from, at - from)
end

# The value of a hex digit, or -1.
def hex_digit(c: String) -> Int
  index = "0123456789abcdef".index_of(c.downcase)
  return -1 if c.length != 1 or index.none?

  index.unwrap!
end

# `fpconv_dtoa` (the Grisu digits of Redis's deps/fpconv): the shortest
# digits that read back as `x`, written plain when the exponent is small, else
# as `d.ddde+X`. The digits come from `Float.to_s`, which is also shortest.
def shortest(x: Float) -> String
  text = x.abs.to_s
  mantissa = text
  power = 0
  at = text.index_of("e")
  if at.some?
    mantissa = text.slice(0, at.unwrap!)
    power = unsigned(text.slice(at.unwrap! + 1, text.length - at.unwrap! - 1)).to_i!
    if text.slice(at.unwrap! + 1, 1) == "-"
      power = 0 - power
    end
  end

  pieces = mantissa.split(".")
  fraction = ""
  if pieces.size > 1
    fraction = pieces[1]
  end

  digits = "#{pieces[0]}#{fraction}"
  k = power - fraction.length
  while digits.length > 1 and digits.start_with?("0")
    digits = digits.slice(1, digits.length - 1)
  end

  while digits.length > 1 and digits.end_with?("0")
    digits = digits.slice(0, digits.length - 1)
    k = k + 1
  end

  sign = ""
  if x < 0.0
    sign = "-"
  end

  "#{sign}#{emitted(digits, k)}"
end

# The number `digits` times 10 to the `k`, as fpconv's `emit_digits` writes it.
def emitted(digits: String, k: Int) -> String
  count = digits.length
  power = (k + count - 1).abs
  return "#{digits}#{zeros(k)}" if k >= 0 and power < count + 7

  if k < 0 and (k > -7 or power < 4)
    offset = count - k.abs
    return "0.#{zeros(0 - offset)}#{digits}" if offset <= 0

    return "#{digits.slice(0, offset)}.#{digits.slice(offset, count - offset)}"
  end

  sign = "+"
  if k + count - 1 < 0
    sign = "-"
  end

  head = digits.slice(0, 1)
  if count > 1
    head = "#{head}.#{digits.slice(1, count - 1)}"
  end

  "#{head}e#{sign}#{power}"
end

def or_zero(digits: String) -> String
  return "0" if digits.empty?

  digits
end

def zeros(count: Int) -> String = List.repeat("0", count).join("")
