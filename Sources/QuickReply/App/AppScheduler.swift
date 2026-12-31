import Dispatch

// The packaged app only schedules on DispatchQueue.main. Keep test schedulers out of its link graph.
#if QUICKREPLY_DISTRIBUTION
    typealias AppScheduler = DispatchQueue
#else
    import CombineSchedulers

    typealias AppScheduler = AnySchedulerOf<DispatchQueue>
#endif
