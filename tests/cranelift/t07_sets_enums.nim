type
  Color = enum
    cRed, cGreen, cBlue, cYellow, cCyan
  SmallSet = set[Color]
  CharSet = set[char]

var cs: SmallSet = {cRed, cBlue}
cs.incl(cYellow)
cs.excl(cRed)
echo "small:", (cBlue in cs), " ", (cRed in cs), " card=", card(cs)
let cs2 = cs + {cCyan} - {cBlue}
echo "small2:", (cCyan in cs2), " ", (cYellow in cs2), " ", (cBlue in cs2), " card=", card(cs2)

var digits: CharSet = {'0'..'9'}
var hex: CharSet = digits + {'a'..'f', 'A'..'F'}
hex.excl('0')
echo "char:", ('5' in hex), " ", ('0' in hex), " ", ('f' in hex), " ", ('z' in hex), " card=", card(hex)
let inter = digits * hex
echo "inter_card=", card(inter)
