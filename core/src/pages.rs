use std::alloc::{GlobalAlloc, Layout, System};

const PAGE: usize = 16 << 10;
const LARGE: usize = 64 << 10;

const PROT_READ_WRITE: i32 = 3;
const MAP_PRIVATE_ANON: i32 = 0x1002;

extern "C" {
    fn mmap(at: *mut u8, len: usize, prot: i32, flags: i32, fd: i32, offset: i64) -> *mut u8;
    fn munmap(at: *mut u8, len: usize) -> i32;
}

struct Pages;

#[global_allocator]
static ALLOCATOR: Pages = Pages;

fn large(l: &Layout) -> bool {
    l.size() >= LARGE && l.align() <= PAGE
}

unsafe impl GlobalAlloc for Pages {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        if !large(&l) {
            return System.alloc(l);
        }
        let Some(len) = l.size().checked_next_multiple_of(PAGE) else { return std::ptr::null_mut() };
        let p = mmap(std::ptr::null_mut(), len, PROT_READ_WRITE, MAP_PRIVATE_ANON, -1, 0);
        if p as isize == -1 {
            std::ptr::null_mut()
        } else {
            p
        }
    }

    unsafe fn alloc_zeroed(&self, l: Layout) -> *mut u8 {
        if large(&l) {
            self.alloc(l)
        } else {
            System.alloc_zeroed(l)
        }
    }

    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        if large(&l) {
            munmap(p, l.size().next_multiple_of(PAGE));
        } else {
            System.dealloc(p, l);
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn buffers_grow_across_the_limit_and_come_zeroed() {
        let mut v: Vec<u8> = Vec::new();
        for i in 0..1_000_000u32 {
            v.push(i as u8);
        }
        v.truncate(1000);
        v.shrink_to_fit();
        assert!(v.iter().enumerate().all(|(i, b)| *b == i as u8));
        assert!(vec![0u8; 5 << 20].iter().all(|b| *b == 0));
    }
}
