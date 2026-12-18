package com.upchat.app

import androidx.core.content.FileProvider

/** Hands a downloaded update to Android's installer. Own class: no clash with plugins' providers. */
class UpdateFileProvider : FileProvider()
