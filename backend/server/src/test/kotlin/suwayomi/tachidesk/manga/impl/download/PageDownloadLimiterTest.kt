package suwayomi.tachidesk.manga.impl.download

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals

class PageDownloadLimiterTest {
    @Test
    fun capsPagesAcrossFiftyChaptersAndAppliesLimitChanges() = runTest {
        val threads = MutableStateFlow(64)
        val limiter = PageDownloadLimiter(backgroundScope, threads)

        suspend fun verifyBatch(expectedConcurrency: Int) {
            var active = 0
            var completed = 0
            var peak = 0
            val finish = CompletableDeferred<Unit>()
            val chapters = List(50) {
                launch {
                    repeat(3) {
                        limiter.launchPage(this) {
                            active++
                            peak = maxOf(peak, active)
                            finish.await()
                            active--
                            completed++
                        }
                    }
                }
            }

            testScheduler.runCurrent()
            assertEquals(expectedConcurrency, active)
            finish.complete(Unit)
            chapters.forEach { it.join() }
            assertEquals(expectedConcurrency, peak)
            assertEquals(150, completed)
        }

        verifyBatch(64)
        threads.value = 0
        testScheduler.runCurrent()
        verifyBatch(1)
        threads.value = 8
        testScheduler.runCurrent()
        verifyBatch(8)
    }
}
