## Source-grounded expansion of NIM-ASYNC-001. Every awaited branch is bounded.
import std/asyncdispatch

proc main() {.async.} =
  let early = newFuture[void]("early")
  let before = all(early)
  let wrapper = withTimeout(early, 50)
  early.complete()
  echo "source wins: wrapper=", await wrapper
  await sleepAsync(1)
  echo "observer attached before wrapper: ", before.finished

  let late = newFuture[void]("late")
  let lateWrapper = withTimeout(late, 1)
  let after = all(late)
  echo "deadline wins: wrapper=", await lateWrapper
  late.complete()
  await sleepAsync(1)
  echo "observer attached after wrapper: ", after.finished

  let post = newFuture[void]("post")
  let postWrapper = withTimeout(post, 50)
  let postObserver = all(post)
  post.complete()
  discard await postWrapper
  await sleepAsync(1)
  echo "source wins; observer attached after wrapper (control): ", postObserver.finished

  let shared = newFuture[void]("shared")
  let firstWrapper = withTimeout(shared, 5)
  let secondWrapper = withTimeout(shared, 50)
  shared.complete()
  echo "two wrappers: second=", await secondWrapper, " first=", await firstWrapper

  let alreadyDone = newFuture[void]("alreadyDone")
  let alreadyObserver = all(alreadyDone)
  alreadyDone.complete()
  let doneWrapper = withTimeout(alreadyDone, 50)
  discard await doneWrapper
  await sleepAsync(1)
  echo "already completed source observer (control): ", alreadyObserver.finished

waitFor main()
