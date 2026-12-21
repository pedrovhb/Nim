#
#
#           The Nim Compiler
#        (c) Copyright 2017 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

iterator myParentDirs(p: string): string =
  # XXX os's parentDirs is stupid (multiple yields) and triggers an old bug...
  var current = p
  while true:
    current = current.parentDir
    if current.len == 0: break
    yield current

proc getNimbleFile*(conf: ConfigRef; path: string): string =
  ## returns absolute path to nimble file, e.g.: /pathto/cligen.nimble
  result = ""
  var parents = 0
  block packageSearch:
    for d in myParentDirs(path):
      if conf.packageCache.hasKey(d):
        #echo "from cache ", d, " |", packageCache[d], "|", path.splitFile.name
        return conf.packageCache[d]
      inc parents
      if conf.sourceProvider == nil:
        for file in walkFiles(d / "*.nimble"):
          result = file
          break packageSearch
      elif conf.sourceProvider.listFiles != nil:
        for file in conf.sourceProvider.listFiles(AbsoluteDir d):
          if file.string.endsWith(".nimble"):
            result = conf.canonicalizePath(file).string
            break packageSearch
  # we also store if we didn't find anything:
  for d in myParentDirs(path):
    #echo "set cache ", d, " |", result, "|", parents
    conf.packageCache[d] = result
    dec parents
    if parents <= 0: break

proc getPackageName*(conf: ConfigRef; path: string): string =
  ## returns nimble package name, e.g.: `cligen`
  if conf.sourceProvider != nil and conf.sourceProvider.packageName != nil:
    var canonPath = AbsoluteFile(path)
    if not canonPath.isEmpty:
      try:
        canonPath = conf.canonicalizePath(canonPath)
      except OSError:
        discard
    let cacheKey = canonPath.string
    if conf.packageNameCache != nil and conf.packageNameCache.hasKey(cacheKey):
      let cached = conf.packageNameCache[cacheKey]
      if cached.len > 0:
        return cached
    else:
      let mapped = conf.sourceProvider.packageName(canonPath)
      if conf.packageNameCache != nil:
        conf.packageNameCache[cacheKey] = mapped
      if mapped.len > 0:
        return mapped
  let nimblePath = getNimbleFile(conf, path)
  if nimblePath.len > 0:
    return nimblePath.splitFile.name
  if not conf.libpath.isEmpty:
    let libPrefix = conf.libpath.string.strip(leading = false, trailing = true, chars = {'/', '\\'})
    var checkPath = path
    if conf.sourceProvider != nil and path.len > 0:
      try:
        checkPath = conf.canonicalizePath(AbsoluteFile(path)).string
      except OSError:
        discard
    if libPrefix.len > 0 and (checkPath == libPrefix or
       (checkPath.len > libPrefix.len and checkPath.startsWith(libPrefix) and
        checkPath[libPrefix.len] in {'/', '\\'})):
      return "stdlib"
  return "unknown"
