#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "bzlib.h"

JNIEXPORT jlong JNICALL
Java_dev_chauveau_sotto_storage_NativeBzip2InputStream_nativeCreate(
    JNIEnv *env,
    jclass clazz
) {
    (void) env;
    (void) clazz;
    bz_stream *stream = (bz_stream *) calloc(1, sizeof(bz_stream));
    if (stream == NULL) return 0;
    int rc = BZ2_bzDecompressInit(stream, 0, 0);
    if (rc != BZ_OK) {
        free(stream);
        return 0;
    }
    return (jlong) (intptr_t) stream;
}

JNIEXPORT jint JNICALL
Java_dev_chauveau_sotto_storage_NativeBzip2InputStream_nativeDecompress(
    JNIEnv *env,
    jclass clazz,
    jlong handle,
    jbyteArray inArray,
    jint inOffset,
    jint inLength,
    jbyteArray outArray,
    jint outOffset,
    jint outLength,
    jintArray countsOut
) {
    (void) clazz;
    bz_stream *stream = (bz_stream *) (intptr_t) handle;
    if (stream == NULL || inArray == NULL || outArray == NULL || countsOut == NULL) {
        return BZ_PARAM_ERROR;
    }

    jsize inCap = (*env)->GetArrayLength(env, inArray);
    jsize outCap = (*env)->GetArrayLength(env, outArray);
    jsize countsCap = (*env)->GetArrayLength(env, countsOut);
    if (inOffset < 0 || inLength < 0 || inOffset > inCap - inLength ||
        outOffset < 0 || outLength < 0 || outOffset > outCap - outLength ||
        countsCap < 2) {
        return BZ_PARAM_ERROR;
    }

    jbyte *inPtr = (*env)->GetByteArrayElements(env, inArray, NULL);
    jbyte *outPtr = (*env)->GetByteArrayElements(env, outArray, NULL);
    if (inPtr == NULL || outPtr == NULL) {
        if (inPtr != NULL) (*env)->ReleaseByteArrayElements(env, inArray, inPtr, JNI_ABORT);
        if (outPtr != NULL) (*env)->ReleaseByteArrayElements(env, outArray, outPtr, JNI_ABORT);
        return BZ_MEM_ERROR;
    }

    stream->next_in = (char *) (inPtr + inOffset);
    stream->avail_in = (unsigned int) inLength;
    stream->next_out = (char *) (outPtr + outOffset);
    stream->avail_out = (unsigned int) outLength;

    int rc = BZ2_bzDecompress(stream);

    jint counts[2];
    counts[0] = inLength - (jint) stream->avail_in;
    counts[1] = outLength - (jint) stream->avail_out;

    (*env)->ReleaseByteArrayElements(env, inArray, inPtr, JNI_ABORT);
    (*env)->ReleaseByteArrayElements(env, outArray, outPtr, 0);
    (*env)->SetIntArrayRegion(env, countsOut, 0, 2, counts);

    return rc;
}

JNIEXPORT void JNICALL
Java_dev_chauveau_sotto_storage_NativeBzip2InputStream_nativeDestroy(
    JNIEnv *env,
    jclass clazz,
    jlong handle
) {
    (void) env;
    (void) clazz;
    bz_stream *stream = (bz_stream *) (intptr_t) handle;
    if (stream != NULL) {
        BZ2_bzDecompressEnd(stream);
        free(stream);
    }
}
