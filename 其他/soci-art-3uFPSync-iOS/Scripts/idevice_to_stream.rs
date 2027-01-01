
// Upstream idevice-ffi no longer exports `idevice_to_stream`; the vendored
// idevice.h declares it and the classic ATC TLS path links it. This snippet is
// appended to ffi/src/lib.rs by the CI build: it wraps the Idevice's socket in
// a ReadWriteOpaque stream (consumes the IdeviceHandle, like upstream did).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn idevice_to_stream(
    idevice: *mut IdeviceHandle,
    stream: *mut *mut ReadWriteOpaque,
) -> *mut IdeviceFfiError {
    if idevice.is_null() || stream.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let dev = unsafe { Box::from_raw(idevice) };
    match dev.0.get_socket() {
        Some(sock) => {
            let boxed = Box::new(ReadWriteOpaque { inner: Some(sock) });
            unsafe { *stream = Box::into_raw(boxed) };
            null_mut()
        }
        None => ffi_err!(IdeviceError::FfiInvalidArg),
    }
}

// The functions below read/write a `ReadWriteOpaque` stream (the object
// `idevice_to_stream` returns) through its boxed `dyn ReadWrite`.
// `adapter_recv` / `adapter_send` reinterpret their pointer as an
// `AdapterStreamHandle` (`jktcp::handle::StreamHandle`), which is only valid
// for streams from `adapter_connect`; the ATC TLS stream is a different type,
// so those functions read its memory as a `StreamHandle` and crash.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn idevice_stream_read(
    stream: *mut ReadWriteOpaque,
    data: *mut u8,
    length: *mut usize,
    max_length: usize,
) -> *mut IdeviceFfiError {
    use tokio::io::AsyncReadExt;
    if stream.is_null() || data.is_null() || length.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let opaque = unsafe { &mut *stream };
    let Some(inner) = opaque.inner.as_mut() else {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    };
    let cap = max_length.min(4096);
    let res: Result<Vec<u8>, std::io::Error> = run_sync(async move {
        let mut buf = vec![0u8; cap];
        let n = inner.read(&mut buf).await?;
        buf.truncate(n);
        Ok(buf)
    });
    match res {
        Ok(received) => {
            let len = received.len();
            if len > max_length {
                return ffi_err!(IdeviceError::FfiBufferTooSmall(len, max_length));
            }
            unsafe {
                std::ptr::copy_nonoverlapping(received.as_ptr(), data, len);
                *length = len;
            }
            null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn idevice_stream_write(
    stream: *mut ReadWriteOpaque,
    data: *const u8,
    length: usize,
) -> *mut IdeviceFfiError {
    use tokio::io::AsyncWriteExt;
    if stream.is_null() || data.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let opaque = unsafe { &mut *stream };
    let Some(inner) = opaque.inner.as_mut() else {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    };
    let slice = unsafe { std::slice::from_raw_parts(data, length) };
    let res: Result<(), std::io::Error> = run_sync(async move {
        inner.write_all(slice).await?;
        inner.flush().await
    });
    match res {
        Ok(()) => null_mut(),
        Err(e) => ffi_err!(e),
    }
}
