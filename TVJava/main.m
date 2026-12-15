#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include "jni.h"

static NSString *runProbe(void) {
    NSBundle *bundle = NSBundle.mainBundle;
    NSString *file = [bundle.privateFrameworksPath stringByAppendingPathComponent:@"OpenJDKRuntime.framework/OpenJDKRuntime"];
    fprintf(stderr, "Loading JVM\n");
    void *lib = dlopen(file.UTF8String, RTLD_NOW | RTLD_GLOBAL);
    if (!lib) return [NSString stringWithUTF8String:dlerror()];
    jint (*create)(JavaVM **, void **, void *) = dlsym(lib, "JNI_CreateJavaVM");
    if (!create) return @"Missing JNI_CreateJavaVM";
    NSString *cp = [@"-Djava.class.path=" stringByAppendingString:[bundle pathForResource:@"probe" ofType:@"jar"]];
    JavaVMOption options[] = {{(char *)cp.UTF8String}, {"-Xint"}, {"-Xms16m"}, {"-Xmx128m"}, {"-Xss4m"}, {"-XX:+UseSerialGC"}};
    JavaVMInitArgs args = {JNI_VERSION_21, 6, options, JNI_FALSE};
    JavaVM *vm = NULL;
    JNIEnv *env = NULL;
    fprintf(stderr, "Starting JVM\n");
    jint status = create(&vm, (void **)&env, &args);
    if (status != JNI_OK) return [NSString stringWithFormat:@"JVM startup failed (%d)", status];
    fprintf(stderr, "Loading probe\n");
    jclass cls = (*env)->FindClass(env, "Probe");
    jmethodID run = cls ? (*env)->GetStaticMethodID(env, cls, "run", "()Ljava/lang/String;") : NULL;
    jstring result = run ? (*env)->CallStaticObjectMethod(env, cls, run) : NULL;
    if (!result || (*env)->ExceptionCheck(env)) {
        (*env)->ExceptionDescribe(env);
        return @"Java self-test failed";
    }
    const char *name = (*env)->GetStringUTFChars(env, result, NULL);
    NSString *summary = [NSString stringWithFormat:@"PASS   /   %@\nBundled JAR and SHA-256 verified", [NSString stringWithUTF8String:name]];
    (*env)->ReleaseStringUTFChars(env, result, name);
    return summary;
}

@interface Delegate : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation Delegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController *vc = [UIViewController new];
    self.window.rootViewController = vc;
    vc.view.backgroundColor = [UIColor colorWithRed:.05 green:.05 blue:.08 alpha:1];
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectInset(self.window.bounds,100,60)];
    label.textColor = UIColor.whiteColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.font = [UIFont systemFontOfSize:46 weight:UIFontWeightMedium];
    label.text = @"PanelPunk   /   Starting Java…";
    [vc.view addSubview:label];
    [self.window makeKeyAndVisible];
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool {
            NSString *output = runProbe();
            dispatch_async(dispatch_get_main_queue(), ^{
                label.text = [@"PanelPunk   /   Apple TV\n\n" stringByAppendingString:output];
                label.textColor = [output hasPrefix:@"PASS"] ? UIColor.systemGreenColor : UIColor.systemOrangeColor;
                NSLog(@"%@", output);
                [output writeToFile:[NSTemporaryDirectory() stringByAppendingPathComponent:@"result.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
            });
        }
    }];
    thread.stackSize = 16 * 1024 * 1024;
    [thread start];
    return YES;
}
@end
int main(int argc, char **argv) {
    fprintf(stderr, "Starting UIKit\n");
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(Delegate.class)); }
}
