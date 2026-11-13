discard """
  matrix: "--mm:arc; --mm:orc; --mm:refc"
"""

block: # bug #6369
  var channel: Channel[int]

  # Reopening an unused channel does not require a buffer allocation.
  channel.open()
  channel.close()

  for capacity in [0, 1, 3, 0]:
    channel.open(capacity)
    doAssert channel.peek() == 0
    doAssert not channel.tryRecv().dataAvailable

    doAssert channel.trySend(capacity)
    doAssert channel.recv() == capacity
    channel.close()
    doAssert channel.peek() == -1

  # A previous close can also leave queued values in the old buffer.
  channel.open(2)
  channel.send(1)
  channel.send(2)
  channel.close()

  channel.open(1)
  doAssert channel.peek() == 0
  doAssert channel.trySend(3)
  doAssert not channel.trySend(4)
  doAssert channel.recv() == 3
  channel.close()
