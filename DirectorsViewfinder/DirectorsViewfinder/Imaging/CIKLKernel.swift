//
//  CIKLKernel.swift
//  DirectorsViewfinder
//
//  (Intentionally empty.)
//
//  The Apple Log / LogC3 / per-camera log curves build their CIColorKernels
//  directly with CIColorKernel(source:). That initializer is marked deprecated
//  (iOS 12) in favour of Metal-compiled CIKernels, but CIKL still works on the
//  iOS 18 minimum target and avoids adding a Metal build step. The resulting
//  deprecation warnings are benign and cannot be suppressed per-call in Swift
//  (the CI_SILENCE_GL_DEPRECATION flag only affects the Objective-C API). If we
//  later add a .ci.metal build phase, migrate those kernels here.
//
