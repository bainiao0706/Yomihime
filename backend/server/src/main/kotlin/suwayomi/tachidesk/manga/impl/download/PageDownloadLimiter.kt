package suwayomi.tachidesk.manga.impl.download

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import suwayomi.tachidesk.server.ServerConfig.Companion.MAX_DOWNLOAD_THREADS

class PageDownloadLimiter internal constructor(
    scope: CoroutineScope,
    threads: StateFlow<Int>,
) {
    private var reserved = MAX_DOWNLOAD_THREADS - threads.value.coerceIn(1, MAX_DOWNLOAD_THREADS)
    private val semaphore = Semaphore(MAX_DOWNLOAD_THREADS, acquiredPermits = reserved)

    init {
        scope.launch {
            threads.collectLatest { value ->
                val target = MAX_DOWNLOAD_THREADS - value.coerceIn(1, MAX_DOWNLOAD_THREADS)
                // Lower the limit as existing transfers finish, keeping their permits valid.
                while (reserved < target) {
                    semaphore.acquire()
                    reserved++
                }
                while (reserved > target) {
                    semaphore.release()
                    reserved--
                }
            }
        }
    }

    suspend fun launchPage(
        scope: CoroutineScope,
        download: suspend () -> Unit,
    ) {
        semaphore.acquire()
        // Register completion outside the child so cancellation before it starts also releases the permit.
        scope.launch { download() }.invokeOnCompletion { semaphore.release() }
    }
}
