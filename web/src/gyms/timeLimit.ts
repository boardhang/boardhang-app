// A time limit for a request, so nothing in the gym pages waits for ever on a connection
// that never answers.

/** Run `task` for at most `ms`. The answer is the task's, or null once the time is up; the
 *  signal handed to the task is then aborted, so a request made with it is cancelled. A
 *  task that fails before that rejects as it would alone. */
export async function withTimeLimit<T>(ms: number, task: (signal: AbortSignal) => PromiseLike<T>): Promise<T | null> {
  const abort = new AbortController()
  let timer: ReturnType<typeof setTimeout> | undefined
  const timeUp = new Promise<null>((resolve) => {
    timer = setTimeout(() => {
      abort.abort()
      resolve(null)
    }, ms)
  })
  try {
    return await Promise.race([task(abort.signal), timeUp])
  } finally {
    clearTimeout(timer)
  }
}
