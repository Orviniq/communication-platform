package com.example.communication_platform

/** Both handlers live on the same messenger. Only the run control channel
 * receives standDown and reports finished. */
internal class DeliveryChannels<C : Any>(
    sustained: Boolean,
    background: () -> C,
    service: () -> C,
) {
    val catchUp = background()
    private val control = service()
    val lifecycle = if (sustained) control else catchUp
}

/** These transitions are confined to the Android main looper. */
internal class DeliveryOwners<C : Any> {
    var foreground: C? = null
        private set

    private var returningToService = false

    fun attach(channel: C, sustainedRunning: Boolean, displace: () -> Unit) {
        foreground = channel
        returningToService = sustainedRunning
        displace()
    }

    fun detach(channel: C, tryStart: () -> Unit) {
        if (foreground !== channel) return
        foreground = null
        tryStart()
    }

    fun sustainedFinished(tryStart: () -> Unit) {
        val resume = returningToService && foreground == null
        returningToService = false
        // Consume the handoff once. An ordinary failure must never spin up
        // another isolate. The caller also checks the service is still up.
        if (resume) tryStart()
    }

    fun route(
        deferredRunning: Boolean,
        sustained: C?,
        deliver: (C) -> Boolean,
        startDeferred: () -> Boolean,
    ): Boolean {
        if (deferredRunning || (sustained != null && (foreground != null || returningToService))) return false
        return (foreground ?: sustained)?.let(deliver) ?: startDeferred()
    }
}

internal class DeliveryTick<C : Any> {
    private var owner: C? = null
    private var pending: (() -> Unit)? = null

    fun begin(
        channel: C,
        arm: (Runnable) -> Unit,
        disarm: (Runnable) -> Unit,
        invoke: (C, String, () -> Unit) -> Unit,
        complete: () -> Unit,
    ): Boolean {
        if (pending != null) return false
        var settled = false
        lateinit var done: () -> Unit
        val timeout = Runnable { done() }
        done = {
            if (!settled) {
                settled = true
                disarm(timeout)
                owner = null
                pending = null
                complete()
            }
        }
        owner = channel
        pending = done
        arm(timeout)
        try {
            invoke(channel, "runCatchUp", done)
        } catch (_: Exception) {
            done()
        }
        return true
    }

    fun cancel(channel: C? = owner) {
        if (channel === owner) pending?.invoke()
    }
}
