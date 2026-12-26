//! Keeps large allocations, and what a burst adds of smaller ones, in unlinked temporary files. The
//! system ends the tunnel at 50 MiB of footprint, which counts a process's own memory but not the
//! pages of a file it maps.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::UnsafeCell;
use std::ffi::{CStr, c_char, c_int};
use std::ptr;
use std::sync::atomic::{AtomicPtr, AtomicUsize, Ordering};

const LARGE: usize = 256 << 10;
const MIDDLING: usize = 8 << 10;
/// What the heap holds of blocks between the two, mostly network buffers; more share one file.
const IN_HEAP: usize = 4 << 20;
const PAGE: usize = 16 << 10;
const SHARED_PAGES: usize = 8192;
const WORTH_CUTTING: usize = 64;
const SLOTS: usize = 2048;
const PROBES: usize = 64;
const SPARE_DISK: u64 = 256 << 20;
/// Readable from the first unlock on: a page may come back from the file while the phone is locked.
const UNTIL_FIRST_UNLOCK: c_int = 3;

static DIRECTORY: AtomicPtr<c_char> = AtomicPtr::new(ptr::null_mut());
static MAPPED: AtomicUsize = AtomicUsize::new(0);
static IN_HEAP_NOW: AtomicUsize = AtomicUsize::new(0);
/// Tells a mapping from the system's memory, which takes over whenever no file can be had.
static OWNED: [AtomicUsize; SLOTS] = [const { AtomicUsize::new(0) }; SLOTS];

unsafe extern "C" {
    fn mkstemp_dprotected_np(path: *mut c_char, class: c_int, flags: c_int) -> c_int;
}

struct FileMemory;

#[global_allocator]
static ALLOCATOR: FileMemory = FileMemory;

/// Starts keeping large allocations in files under `directory`, a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn flc_file_memory(directory: *const c_char) {
    let directory = unsafe { CStr::from_ptr(directory) }.to_owned();
    DIRECTORY.store(directory.into_raw(), Ordering::Release);
}

#[unsafe(no_mangle)]
pub extern "C" fn flc_file_memory_used() -> u64 {
    MAPPED.load(Ordering::Relaxed) as u64
}

fn paged(size: usize) -> usize {
    size.next_multiple_of(PAGE)
}

fn slots(address: usize) -> impl Iterator<Item = &'static AtomicUsize> {
    let first = (address / PAGE).wrapping_mul(0x9E37_79B9_7F4A_7C15) >> 32;
    (0..PROBES).map(move |step| &OWNED[(first + step) % SLOTS])
}

fn swap(address: usize, from: usize, to: usize) -> bool {
    slots(address).any(|slot| {
        slot.load(Ordering::Relaxed) == from
            && slot
                .compare_exchange(from, to, Ordering::AcqRel, Ordering::Relaxed)
                .is_ok()
    })
}

fn open(length: usize) -> Option<c_int> {
    let directory = DIRECTORY.load(Ordering::Acquire);
    if directory.is_null() || !has_spare_disk() {
        return None;
    }
    let mut path = [0; 1024];
    unsafe {
        let written = libc::snprintf(
            path.as_mut_ptr(),
            path.len(),
            c"%s/m.XXXXXX".as_ptr(),
            directory,
        );
        if usize::try_from(written).is_ok_and(|written| written >= path.len()) {
            return None;
        }
        let file = mkstemp_dprotected_np(path.as_mut_ptr(), UNTIL_FIRST_UNLOCK, 0);
        if file < 0 {
            return None;
        }
        libc::unlink(path.as_ptr());
        if resize(file, length) {
            return Some(file);
        }
        libc::close(file);
        None
    }
}

/// On a full disk a write-back would lose the bytes.
fn has_spare_disk() -> bool {
    unsafe {
        let mut disk: libc::statfs = std::mem::zeroed();
        libc::statfs(DIRECTORY.load(Ordering::Acquire), &raw mut disk) == 0
            && disk.f_bavail.saturating_mul(u64::from(disk.f_bsize)) >= SPARE_DISK
    }
}

fn resize(file: c_int, length: usize) -> bool {
    unsafe { libc::ftruncate(file, length as libc::off_t) == 0 }
}

fn view(file: c_int, length: usize) -> Option<*mut u8> {
    let access = libc::PROT_READ | libc::PROT_WRITE;
    let address = unsafe { libc::mmap(ptr::null_mut(), length, access, libc::MAP_SHARED, file, 0) };
    (address != libc::MAP_FAILED).then_some(address.cast())
}

fn map(layout: Layout) -> Option<*mut u8> {
    if layout.size() < LARGE || layout.align() > PAGE {
        return None;
    }
    let length = paged(layout.size());
    let file = open(length)?;
    let address = view(file, length);
    unsafe { libc::close(file) };
    let address = address?;
    if !swap(address as usize, 0, address as usize) {
        unsafe { libc::munmap(address.cast(), length) };
        return None;
    }
    MAPPED.fetch_add(length, Ordering::Relaxed);
    Some(address)
}

fn is_mapped(memory: *mut u8, layout: Layout) -> bool {
    layout.size() >= LARGE
        && slots(memory as usize).any(|slot| slot.load(Ordering::Relaxed) == memory as usize)
}

struct Shared {
    lock: UnsafeCell<libc::os_unfair_lock>,
    base: AtomicPtr<u8>,
    pages: UnsafeCell<Pages>,
}

struct Pages {
    file: c_int,
    count: usize,
    used: [u64; SHARED_PAGES / 64],
    /// The pages from here on are as the file was made: empty.
    reached: usize,
}

static SHARED: Shared = Shared {
    lock: UnsafeCell::new(libc::OS_UNFAIR_LOCK_INIT),
    base: AtomicPtr::new(ptr::null_mut()),
    pages: UnsafeCell::new(Pages {
        file: -1,
        count: 0,
        used: [0; SHARED_PAGES / 64],
        reached: 0,
    }),
};

// SAFETY: `pages` is only reached through `locked`.
unsafe impl Sync for Shared {}

impl Pages {
    fn find(&self, count: usize) -> Option<usize> {
        let words = self.used.iter().enumerate();
        let first = words
            .filter(|(_, used)| **used != u64::MAX)
            .find_map(|(word, used)| {
                let next = self.used.get(word + 1).copied().unwrap_or(u64::MAX);
                let free = !(u128::from(next) << 64 | u128::from(*used));
                let starts = (1..count).fold(free, |starts, page| starts & (free >> page)) as u64;
                (starts != 0).then(|| word * 64 + starts.trailing_zeros() as usize)
            })?;
        (first + count <= self.count).then_some(first)
    }

    fn flip(&mut self, first: usize, count: usize) {
        for page in first..first + count {
            self.used[page / 64] ^= 1 << (page % 64);
        }
    }

    /// Cuts off the pages behind the last one in use before the system writes them to the disk.
    fn cut(&mut self) {
        let last = self.used.iter().rposition(|used| *used != 0);
        let live = last.map_or(0, |word| {
            word * 64 + 64 - self.used[word].leading_zeros() as usize
        });
        if self.reached - live >= WORTH_CUTTING && resize(self.file, live * PAGE) {
            let whole = resize(self.file, SHARED_PAGES * PAGE);
            self.count = if whole { SHARED_PAGES } else { live };
            self.reached = live;
        }
    }
}

impl Shared {
    fn locked<T>(&self, work: impl FnOnce(&mut Pages) -> T) -> T {
        unsafe {
            libc::os_unfair_lock_lock(self.lock.get());
            let result = work(&mut *self.pages.get());
            libc::os_unfair_lock_unlock(self.lock.get());
            result
        }
    }

    fn take(&self, count: usize) -> Option<*mut u8> {
        self.locked(|pages| {
            if self.base.load(Ordering::Relaxed).is_null() {
                let file = open(SHARED_PAGES * PAGE)?;
                let Some(base) = view(file, SHARED_PAGES * PAGE) else {
                    unsafe { libc::close(file) };
                    return None;
                };
                (pages.file, pages.count) = (file, SHARED_PAGES);
                self.base.store(base, Ordering::Release);
            }
            let first = pages.find(count)?;
            if first + count > pages.reached {
                if !has_spare_disk() {
                    return None;
                }
                pages.reached = first + count;
            }
            pages.flip(first, count);
            MAPPED.fetch_add(count * PAGE, Ordering::Relaxed);
            Some(unsafe { self.base.load(Ordering::Relaxed).add(first * PAGE) })
        })
    }

    fn give(&self, memory: *mut u8, count: usize) {
        self.locked(|pages| {
            let base = self.base.load(Ordering::Relaxed);
            pages.flip((memory as usize - base as usize) / PAGE, count);
            pages.cut();
        });
        MAPPED.fetch_sub(count * PAGE, Ordering::Relaxed);
    }

    fn holds(&self, memory: *mut u8, layout: Layout) -> bool {
        let base = self.base.load(Ordering::Acquire) as usize;
        is_middling(layout.size())
            && base != 0
            && (base..base + SHARED_PAGES * PAGE).contains(&(memory as usize))
    }
}

fn is_middling(size: usize) -> bool {
    size > MIDDLING && size < LARGE
}

fn recount(had: usize, has: usize) {
    if is_middling(had) {
        IN_HEAP_NOW.fetch_sub(had, Ordering::Relaxed);
    }
    if is_middling(has) {
        IN_HEAP_NOW.fetch_add(has, Ordering::Relaxed);
    }
}

fn outside_heap(layout: Layout) -> Option<*mut u8> {
    if !is_middling(layout.size()) {
        return map(layout);
    }
    let full = IN_HEAP_NOW.load(Ordering::Relaxed) >= IN_HEAP
        && layout.align() <= PAGE
        && !DIRECTORY.load(Ordering::Relaxed).is_null();
    full.then(|| SHARED.take(paged(layout.size()) / PAGE))?
}

// Inlined at every allocation, these methods added 2 MB of code.
// SAFETY: every block is the system allocator's, a mapping listed in `OWNED`, or in `SHARED`.
unsafe impl GlobalAlloc for FileMemory {
    #[inline(never)]
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        outside_heap(layout).unwrap_or_else(|| {
            recount(0, layout.size());
            unsafe { System.alloc(layout) }
        })
    }

    #[inline(never)]
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        let Some(memory) = outside_heap(layout) else {
            recount(0, layout.size());
            return unsafe { System.alloc_zeroed(layout) };
        };
        if is_middling(layout.size()) {
            unsafe { memory.write_bytes(0, layout.size()) };
        }
        memory
    }

    #[inline(never)]
    unsafe fn dealloc(&self, memory: *mut u8, layout: Layout) {
        if layout.size() >= LARGE && swap(memory as usize, memory as usize, 0) {
            let length = paged(layout.size());
            unsafe { libc::munmap(memory.cast(), length) };
            MAPPED.fetch_sub(length, Ordering::Relaxed);
        } else if SHARED.holds(memory, layout) {
            SHARED.give(memory, paged(layout.size()) / PAGE);
        } else {
            recount(layout.size(), 0);
            unsafe { System.dealloc(memory, layout) };
        }
    }

    #[inline(never)]
    unsafe fn realloc(&self, memory: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        let (mapped, shared) = (is_mapped(memory, layout), SHARED.holds(memory, layout));
        let (had, wants) = (paged(layout.size()), paged(size));
        if shared && is_middling(size) && wants == had {
            return memory;
        }
        if mapped && size >= LARGE && wants <= had {
            if wants < had {
                unsafe { libc::munmap(memory.add(wants).cast(), had - wants) };
                MAPPED.fetch_sub(had - wants, Ordering::Relaxed);
            }
            return memory;
        }
        let resized = unsafe { Layout::from_size_align_unchecked(size, layout.align()) };
        let moved = match outside_heap(resized) {
            Some(moved) => moved,
            None if !mapped && !shared => {
                recount(layout.size(), size);
                return unsafe { System.realloc(memory, layout, size) };
            }
            None => {
                recount(0, size);
                unsafe { System.alloc(resized) }
            }
        };
        if !moved.is_null() {
            unsafe {
                ptr::copy_nonoverlapping(memory, moved, layout.size().min(size));
                self.dealloc(memory, layout);
            }
        }
        moved
    }
}
