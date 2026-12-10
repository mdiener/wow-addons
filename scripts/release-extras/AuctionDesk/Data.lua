-- AuctionDesk price data. This shipped copy is empty: replace it with your
-- collector's output (format: README.md, "Data.lua"). Read at login or /reload.
AuctionDeskData = {
  version = 1,
  generated = 0,
  houses = {
    [114] = { name = "Horde", faction = "Horde", cut = 0.05, items = {} },
    [111] = { name = "Alliance", faction = "Alliance", cut = 0.05, items = {} },
    [117] = { name = "Blackwater", faction = "Neutral", cut = 0.15, items = {
      -- [itemID] = "usual,min,qty,listings,spd,avg,book"   (copper per unit; empty = unknown)
      -- [2589] = "27,20,18078,492,533.5,27,0.2",
    } },
  },
}
