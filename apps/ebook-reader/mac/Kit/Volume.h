#import <Foundation/Foundation.h>
#import "book_reader.h"

BookReader *_Nullable shiori_open(NSURL *_Nonnull file, NSString *_Nonnull key, BookFonts *_Nonnull fonts,
                                  NSData *_Nullable marks, BOOL frozen, void (^_Nonnull save)(NSData *_Nonnull),
                                  void (^_Nonnull progress)(double), void (*_Nonnull wake)(void * _Nullable));
