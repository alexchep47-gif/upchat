package kotlinx.parcelize

@Target(AnnotationTarget.CLASS) annotation class Parcelize
@Target(AnnotationTarget.PROPERTY, AnnotationTarget.FIELD) annotation class IgnoredOnParcel
